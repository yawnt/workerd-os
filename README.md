# workerd-os

A diskless x86_64 Linux ISO built from [StageX](https://stagex.tools/) containing only `systemd` and [workerd](https://workerd.dev/). No shell, no SSH, no package manager, no persistent disk.

## Run

Boot the latest release in QEMU with [`examples/hello`](examples/hello) on `http://127.0.0.1:8080` (needs QEMU and Docker; `Ctrl-A X` quits):

```sh
curl -fsSL https://workerd-os.pages.dev/run.sh | sh
```

To boot your own bucket, export `WORKERD_OS_BUCKET` and your `AWS_*` variables first. For bare metal, `dd` the [ISO](https://github.com/yawnt/workerd-os/releases/latest) to a USB stick or drive.

## Configuration

Nodes take their settings from [systemd credentials](https://systemd.io/CREDENTIALS/). The essential one is `workerd.env`, which holds `KEY=VALUE` lines: `WORKERD_OS_BUCKET=s3://<bucket>/<prefix>`, plus `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and, for S3 outside AWS, `AWS_ENDPOINT_URL`. At boot the node runs workerd with the config it finds in that bucket:

```
s3://<bucket>/<prefix>/workerd-os/config.capnp   node config, plus any files it embeds
s3://<bucket>/<prefix>/workerd/                  cluster bucket for workerd deploy --bucket and Durable Object sync
```

For a cluster, add a `cluster` block to `config.capnp`, pass a `workerd.cluster-key` credential (32+ bytes), and set per-node flags such as `--cluster-advertise <ip>:7000` in `WORKERD_EXTRA_ARGS`. A config can expose any `workerd.*` credential to its Workers from `/run/credentials/workerd.service/`, as `examples/hello` does.

## Build

Needs Docker, plus QEMU for `make verify`:

```sh
make build   # reproducible: rebuilding a release tag matches its SHA256SUMS
make verify  # boots the ISO four ways (BIOS/UEFI, CD/disk) and checks examples/hello
```

## Limitations

This is a proof of concept, so do not run it in production. HTTP and cluster traffic are unencrypted, and anyone who can write to the bucket runs code on every node.
