package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// Example "GET Bucket (List Objects)" from the AWS SigV4 for S3 documentation.
func TestSignMatchesAWSExample(t *testing.T) {
	c := &s3Client{region: "us-east-1", accessKey: "AKIAIOSFODNN7EXAMPLE", secret: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"}
	req, _ := http.NewRequest(http.MethodGet, "https://examplebucket.s3.amazonaws.com/?"+canonicalQuery(url.Values{"max-keys": {"2"}, "prefix": {"J"}}), nil)
	req.Header.Set("x-amz-content-sha256", emptySHA256)
	c.sign(req, time.Date(2013, 5, 24, 0, 0, 0, 0, time.UTC))

	want := "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7"
	if got := req.Header.Get("Authorization"); got != want {
		t.Fatalf("Authorization\n got: %s\nwant: %s", got, want)
	}
}

func fakeS3(t *testing.T, pages []string, objects map[string]string) *s3Client {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("list-type") == "2" {
			page := 0
			fmt.Sscan(r.URL.Query().Get("continuation-token"), &page)
			fmt.Fprint(w, pages[page])
			return
		}
		body, ok := objects[strings.TrimPrefix(r.URL.Path, "/bucket/")]
		if !ok {
			http.NotFound(w, r)
			return
		}
		fmt.Fprint(w, body)
	}))
	t.Cleanup(srv.Close)
	u, _ := url.Parse(srv.URL)
	return &s3Client{endpoint: u, region: "auto", accessKey: "k", secret: "s", http: srv.Client()}
}

func listXML(truncated bool, next string, keys ...string) string {
	var b strings.Builder
	b.WriteString(`<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">`)
	for _, k := range keys {
		b.WriteString("<Contents><Key>" + k + "</Key></Contents>")
	}
	fmt.Fprintf(&b, "<IsTruncated>%t</IsTruncated><NextContinuationToken>%s</NextContinuationToken></ListBucketResult>", truncated, next)
	return b.String()
}

func TestSyncFollowsPagesAndSkipsDirectoryMarkers(t *testing.T) {
	c := fakeS3(t,
		[]string{
			listXML(true, "1", "p/workerd-os/", "p/workerd-os/config.capnp"),
			listXML(false, "", "p/workerd-os/js/worker.js"),
		},
		map[string]string{"p/workerd-os/config.capnp": "cfg", "p/workerd-os/js/worker.js": "js"},
	)
	dir := t.TempDir()
	if err := c.sync("bucket", "p/workerd-os/", dir); err != nil {
		t.Fatal(err)
	}
	for rel, want := range map[string]string{"config.capnp": "cfg", "js/worker.js": "js"} {
		got, err := os.ReadFile(filepath.Join(dir, rel))
		if err != nil || string(got) != want {
			t.Errorf("%s = %q, %v; want %q", rel, got, err, want)
		}
	}
}

func TestSyncRefusesKeysOutsidePrefix(t *testing.T) {
	c := fakeS3(t, []string{listXML(false, "", "p/workerd-os/../escape")}, map[string]string{"p/workerd-os/../escape": "x"})
	dir := t.TempDir()
	err := c.sync("bucket", "p/workerd-os/", filepath.Join(dir, "run"))
	if err == nil || !strings.Contains(err.Error(), "escapes") {
		t.Fatalf("sync error = %v; want refusal", err)
	}
	if _, statErr := os.Stat(filepath.Join(dir, "escape")); !os.IsNotExist(statErr) {
		t.Fatalf("file written outside target dir: %v", statErr)
	}
}
