// workerd-wrapped copies s3://bucket/prefix/workerd-os/ from WORKERD_OS_BUCKET into $RUNTIME_DIRECTORY,
// then replaces itself with workerd serving its config.capnp, via execve so no wrapper process remains.
//
// Without WORKERD_OS_BUCKET it exits 78 (EX_CONFIG): credentials only change on reboot, so retrying is pointless.
package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"
)

const (
	workerdBin     = "/usr/local/bin/workerd"
	nodeConfigDir  = "workerd-os"
	deploymentsDir = "workerd"
	emptySHA256    = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
)

func main() {
	config, err := resolveConfig()
	if err != nil {
		fmt.Fprintf(os.Stderr, "workerd-wrapped: %v\n", err)
		if errors.Is(err, errNoConfig) {
			os.Exit(78)
		}
		os.Exit(1)
	}
	args := append([]string{"workerd", "serve", "--verbose", "--experimental"}, strings.Fields(os.Getenv("WORKERD_EXTRA_ARGS"))...)
	args = append(args, config)
	fmt.Fprintf(os.Stderr, "workerd-wrapped: exec workerd with %s\n", config)
	err = syscall.Exec(workerdBin, args, os.Environ())
	fmt.Fprintf(os.Stderr, "workerd-wrapped: exec %s: %v\n", workerdBin, err)
	os.Exit(1)
}

var errNoConfig = errors.New("WORKERD_OS_BUCKET is not set in workerd.env; nothing to serve")

func resolveConfig() (string, error) {
	if creds := os.Getenv("CREDENTIALS_DIRECTORY"); creds != "" {
		if key := filepath.Join(creds, "workerd.cluster-key"); exists(key) {
			os.Setenv("WORKERD_CLUSTER_KEY_FILE", key)
		}
	}

	root := os.Getenv("WORKERD_OS_BUCKET")
	if root == "" {
		return "", errNoConfig
	}
	u, err := url.Parse(root)
	if err != nil || u.Scheme != "s3" || u.Host == "" {
		return "", fmt.Errorf("WORKERD_OS_BUCKET must look like s3://bucket[/prefix], got %q", root)
	}
	bucket, prefix := u.Host, strings.Trim(u.Path, "/")
	if os.Getenv("WORKERD_CLUSTER_BUCKET") == "" {
		os.Setenv("WORKERD_CLUSTER_BUCKET", "s3://"+path.Join(bucket, prefix, deploymentsDir))
	}

	dir := os.Getenv("RUNTIME_DIRECTORY")
	if dir == "" {
		return "", errors.New("RUNTIME_DIRECTORY is not set; run from workerd.service")
	}
	client, err := newS3Client()
	if err != nil {
		return "", err
	}
	if err := client.sync(bucket, path.Join(prefix, nodeConfigDir)+"/", dir); err != nil {
		return "", err
	}
	cfg := filepath.Join(dir, "config.capnp")
	if !exists(cfg) {
		return "", fmt.Errorf("s3://%s/config.capnp not found", path.Join(bucket, prefix, nodeConfigDir))
	}
	return cfg, nil
}

func exists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}

type s3Client struct {
	endpoint                         *url.URL // nil means AWS virtual-hosted endpoints
	region, accessKey, secret, token string
	http                             *http.Client
}

func newS3Client() (*s3Client, error) {
	c := &s3Client{
		region:    os.Getenv("AWS_REGION"),
		accessKey: os.Getenv("AWS_ACCESS_KEY_ID"),
		secret:    os.Getenv("AWS_SECRET_ACCESS_KEY"),
		token:     os.Getenv("AWS_SESSION_TOKEN"),
		http:      &http.Client{Timeout: 30 * time.Second},
	}
	if c.region == "" {
		c.region = "us-east-1"
	}
	if c.accessKey == "" || c.secret == "" {
		return nil, errors.New("AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY are required to read WORKERD_OS_BUCKET")
	}
	if ep := os.Getenv("AWS_ENDPOINT_URL"); ep != "" {
		u, err := url.Parse(ep)
		if err != nil || u.Host == "" {
			return nil, fmt.Errorf("invalid AWS_ENDPOINT_URL %q", ep)
		}
		c.endpoint = u
	}
	return c, nil
}

type listPage struct {
	Contents []struct {
		Key string `xml:"Key"`
	} `xml:"Contents"`
	IsTruncated           bool   `xml:"IsTruncated"`
	NextContinuationToken string `xml:"NextContinuationToken"`
}

func (c *s3Client) sync(bucket, prefix, dir string) error {
	var token string
	count := 0
	for {
		q := url.Values{"list-type": {"2"}, "prefix": {prefix}}
		if token != "" {
			q.Set("continuation-token", token)
		}
		body, err := c.get(bucket, "", q)
		if err != nil {
			return err
		}
		var page listPage
		err = xml.NewDecoder(body).Decode(&page)
		body.Close()
		if err != nil {
			return fmt.Errorf("list s3://%s/%s: %w", bucket, prefix, err)
		}
		for _, obj := range page.Contents {
			rel := strings.TrimPrefix(obj.Key, prefix)
			if rel == "" || strings.HasSuffix(rel, "/") {
				continue
			}
			if !filepath.IsLocal(rel) {
				return fmt.Errorf("refusing s3://%s/%s: key escapes %s", bucket, obj.Key, prefix)
			}
			if err := c.download(bucket, obj.Key, filepath.Join(dir, rel)); err != nil {
				return err
			}
			count++
		}
		if !page.IsTruncated {
			break
		}
		token = page.NextContinuationToken
	}
	fmt.Fprintf(os.Stderr, "workerd-wrapped: fetched %d objects from s3://%s/%s\n", count, bucket, prefix)
	return nil
}

func (c *s3Client) download(bucket, key, dst string) error {
	body, err := c.get(bucket, key, nil)
	if err != nil {
		return err
	}
	defer body.Close()
	if err := os.MkdirAll(filepath.Dir(dst), 0o700); err != nil {
		return err
	}
	f, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err != nil {
		return err
	}
	if _, err := io.Copy(f, body); err != nil {
		f.Close()
		return fmt.Errorf("download s3://%s/%s: %w", bucket, key, err)
	}
	return f.Close()
}

func (c *s3Client) get(bucket, key string, query url.Values) (io.ReadCloser, error) {
	u := &url.URL{Scheme: "https", Host: bucket + ".s3." + c.region + ".amazonaws.com", Path: "/" + key}
	if c.endpoint != nil {
		u = &url.URL{Scheme: c.endpoint.Scheme, Host: c.endpoint.Host, Path: strings.TrimSuffix(c.endpoint.Path, "/") + "/" + bucket + "/" + key}
	}
	u.RawPath = awsEscape(u.Path, true)
	u.RawQuery = canonicalQuery(query)

	req, err := http.NewRequest(http.MethodGet, u.String(), nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("x-amz-content-sha256", emptySHA256)
	if c.token != "" {
		req.Header.Set("x-amz-security-token", c.token)
	}
	c.sign(req, time.Now())
	resp, err := c.http.Do(req)
	if err != nil {
		return nil, fmt.Errorf("GET s3://%s/%s: %w", bucket, key, err)
	}
	if resp.StatusCode != http.StatusOK {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		resp.Body.Close()
		return nil, fmt.Errorf("GET s3://%s/%s: %s: %s", bucket, key, resp.Status, strings.TrimSpace(string(msg)))
	}
	return resp.Body, nil
}

// sign adds AWS Signature Version 4 headers for an S3 request with an empty payload.
func (c *s3Client) sign(req *http.Request, now time.Time) {
	now = now.UTC()
	amzDate := now.Format("20060102T150405Z")
	date := now.Format("20060102")
	req.Header.Set("x-amz-date", amzDate)

	signed := []string{"host", "x-amz-content-sha256", "x-amz-date"}
	if req.Header.Get("x-amz-security-token") != "" {
		signed = append(signed, "x-amz-security-token")
	}
	var headers strings.Builder
	for _, h := range signed {
		v := req.Header.Get(h)
		if h == "host" {
			v = req.URL.Host
		}
		headers.WriteString(h + ":" + strings.TrimSpace(v) + "\n")
	}
	signedHeaders := strings.Join(signed, ";")
	canonical := strings.Join([]string{req.Method, req.URL.EscapedPath(), req.URL.RawQuery, headers.String(), signedHeaders, emptySHA256}, "\n")

	scope := date + "/" + c.region + "/s3/aws4_request"
	sum := sha256.Sum256([]byte(canonical))
	toSign := "AWS4-HMAC-SHA256\n" + amzDate + "\n" + scope + "\n" + hex.EncodeToString(sum[:])
	key := []byte("AWS4" + c.secret)
	for _, part := range []string{date, c.region, "s3", "aws4_request"} {
		key = hmacSHA256(key, part)
	}
	req.Header.Set("Authorization", fmt.Sprintf("AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s",
		c.accessKey, scope, signedHeaders, hex.EncodeToString(hmacSHA256(key, toSign))))
}

func hmacSHA256(key []byte, msg string) []byte {
	m := hmac.New(sha256.New, key)
	m.Write([]byte(msg))
	return m.Sum(nil)
}

func canonicalQuery(q url.Values) string {
	keys := make([]string, 0, len(q))
	for k := range q {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var parts []string
	for _, k := range keys {
		vs := append([]string(nil), q[k]...)
		sort.Strings(vs)
		for _, v := range vs {
			parts = append(parts, awsEscape(k, false)+"="+awsEscape(v, false))
		}
	}
	return strings.Join(parts, "&")
}

// awsEscape percent-encodes everything except RFC 3986 unreserved characters, as SigV4 requires.
func awsEscape(s string, keepSlash bool) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if 'A' <= c && c <= 'Z' || 'a' <= c && c <= 'z' || '0' <= c && c <= '9' || c == '-' || c == '_' || c == '.' || c == '~' || keepSlash && c == '/' {
			b.WriteByte(c)
		} else {
			fmt.Fprintf(&b, "%%%02X", c)
		}
	}
	return b.String()
}
