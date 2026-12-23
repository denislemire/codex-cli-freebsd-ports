# Codex CLI for FreeBSD

This ports overlay builds [OpenAI Codex 0.180.0](https://github.com/openai/codex/releases/tag/rust-v0.180.0) from source, including V8 and the code-mode helper. The port lives at `misc/codex`.

## Build a package

Use a FreeBSD amd64 host with the Ports Collection at `/usr/ports`. From the repository root, run the following with permission to install build dependencies.

```sh
make -C misc/codex PORTSDIR=/usr/ports BATCH=yes \
    WRKDIRPREFIX="$PWD/work" PACKAGES="$PWD/packages" \
    DISTDIR="$PWD/distfiles" package
```

The package is written to `packages/All/`. The Rust and V8 builds are memory-intensive. Set `MAKE_JOBS_NUMBER` to suit the builder.

## Install

On a compatible FreeBSD system with the runtime dependencies available, run as root from the repository root.

```sh
pkg install ./packages/All/codex-0.180.0.pkg
codex --version
```

## CircleCI

Every branch builds and smoke-tests the package on FreeBSD 16 CURRENT. On `main`, the tested package is also published to the private FreeBSD 16 amd64 catalog.

The publish job uses the `ehws-1password-secrets` context and the serial group `denislemire/ehws-freebsd-16-latest`, so it takes its turn with the other publishers of that catalog. The catalog URL, object-store location, and 1Password item are project environment variables. The service account token comes from the context.

| Variable | Purpose |
| --- | --- |
| `EHWS_PKG_REPO_URL` | HTTPS origin of the catalog. The publisher appends `/${ABI}/latest`. |
| `EHWS_S3_ENDPOINT` | HTTPS endpoint of the S3-compatible store. |
| `EHWS_S3_BUCKET` | Bucket that holds the catalog. |
| `EHWS_OP_ITEM` | 1Password item reference with fields `s3AccessKey` and `s3SecretKey`. |
| `OP_SERVICE_ACCOUNT_TOKEN` | Service account token used to read that item. |

The publisher writes a temporary pkg repo config at runtime and removes it when the job ends. The catalog is unsigned.

## Origin

Based on Hiroki Tagato’s [FreeBSD misc/codex port](https://cgit.freebsd.org/ports/tree/misc/codex?id=153166a964f31b556b5e9f1a9badec4b393399bf). See [COPYRIGHT](COPYRIGHT) for the FreeBSD Ports Collection terms. Codex is distributed under the [Apache License 2.0](https://github.com/openai/codex/blob/rust-v0.180.0/LICENSE).
