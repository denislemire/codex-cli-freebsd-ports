#!/bin/sh
# Publish one tested FreeBSD package into the shared EhWS catalog.
#
# The catalog URL, object store, and 1Password item are supplied by the
# CircleCI context. This script never prints those values or the generated
# pkg repo config.
#
# Required environment:
#   EHWS_PKG_REPO_URL          HTTPS origin; /${ABI}/latest is appended
#   EHWS_S3_ENDPOINT           HTTPS S3-compatible endpoint
#   EHWS_S3_BUCKET             bucket name
#   EHWS_OP_ITEM               1Password item reference
#   OP_SERVICE_ACCOUNT_TOKEN   token used to read s3AccessKey and s3SecretKey
set -eu
# A traced shell would write credentials into the job log.
case $- in
*x*) set +x ;;
esac

work=
cleanup() {
    unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY OP_SERVICE_ACCOUNT_TOKEN
    if [ -n "$work" ]; then
        rm -rf "$work"
    fi
}
trap cleanup EXIT

require() {
    eval "value=\${$1-}"
    if [ -z "$value" ]; then
        printf 'missing %s\n' "$1" >&2
        exit 1
    fi
    case $value in
        *'
'*)
            printf '%s contains a newline\n' "$1" >&2
            exit 1
            ;;
    esac
}

https_origin() {
    require "$1"
    eval "value=\${$1}"
    case $value in
        https://*) ;;
        *)
            printf '%s must be an https URL\n' "$1" >&2
            exit 1
            ;;
    esac
    case $value in
        *[!A-Za-z0-9:/._~-]*)
            printf '%s contains unsupported characters\n' "$1" >&2
            exit 1
            ;;
    esac
    eval "$1=\${value%/}"
}

require CIRCLE_BRANCH
require CIRCLE_SHA1
require CIRCLE_BUILD_NUM
https_origin EHWS_PKG_REPO_URL
https_origin EHWS_S3_ENDPOINT
require EHWS_S3_BUCKET
case $EHWS_S3_BUCKET in
    *[!A-Za-z0-9._-]*)
        printf 'EHWS_S3_BUCKET contains unsupported characters\n' >&2
        exit 1
        ;;
esac
require EHWS_OP_ITEM
case $EHWS_OP_ITEM in
    op://*) ;;
    *)
        printf 'EHWS_OP_ITEM must be a 1Password item reference\n' >&2
        exit 1
        ;;
esac
case ${EHWS_OP_ITEM#op://} in
    *[!A-Za-z0-9/_-]*)
        printf 'EHWS_OP_ITEM contains unsupported characters\n' >&2
        exit 1
        ;;
esac
require OP_SERVICE_ACCOUNT_TOKEN

test "$CIRCLE_BRANCH" = main
checkout=$PWD
test "$CIRCLE_SHA1" = "$(git -c safe.directory="$checkout" rev-parse HEAD)"
package=${1:?package path required}
case $package in
    /*) ;;
    *)
        printf 'package path must be absolute\n' >&2
        exit 1
        ;;
esac
test -f "$package"
test "$(pkg query -F "$package" '%q')" = FreeBSD:16:amd64
target=$(pkg query -F "$package" '%n')
expected=$(pkg query -F "$package" '%n-%v')

umask 077
work=$(mktemp -d)
mkdir -p "$work/repos" "$work/db" "$work/root" "$work/catalog"

# ${ABI} stays literal so pkg expands it for the host.
printf '%s\n' \
    'ehws: {' \
    "  url: \"${EHWS_PKG_REPO_URL}/\${ABI}/latest\"," \
    '  enabled: yes,' \
    '  priority: 10,' \
    '  signature_type: "NONE"' \
    '}' > "$work/repos/ehws.conf"

export AWS_REQUEST_CHECKSUM_CALCULATION=when_required
export AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
export AWS_CONFIG_FILE="$work/aws.conf"
export AWS_DEFAULT_REGION=us-east-1
export AWS_PAGER=
quiet() {
    label=$1
    printf '%s\n' "$label" >&2
    shift
    if ! "$@" >"$work/out" 2>"$work/err"; then
        printf '%s failed\n' "$label" >&2
        rm -f "$work/out" "$work/err"
        exit 1
    fi
    rm -f "$work/err"
}
quiet "configure object store" aws configure set default.s3.addressing_style path

op_field() {
    field=$1
    if ! op read "${EHWS_OP_ITEM}/${field}" >"$work/secret" 2>"$work/err"; then
        printf 'failed to read object-store credentials\n' >&2
        rm -f "$work/secret" "$work/err"
        exit 1
    fi
    rm -f "$work/err"
    value=$(cat "$work/secret")
    rm -f "$work/secret"
    if [ -z "$value" ]; then
        printf 'object-store credential %s is empty\n' "$field" >&2
        exit 1
    fi
    printf '%s' "$value"
}
AWS_ACCESS_KEY_ID=$(op_field s3AccessKey)
AWS_SECRET_ACCESS_KEY=$(op_field s3SecretKey)
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
unset OP_SERVICE_ACCOUNT_TOKEN

prefix=FreeBSD:16:amd64/latest
repo_url="${EHWS_PKG_REPO_URL}/${prefix}"
dest="s3://${EHWS_S3_BUCKET}/${prefix}"

cd "$work"
client() {
    INSTALL_AS_USER=yes pkg -o PKG_DBDIR="$work/db" -R "$work/repos" "$@"
}
# Retain the relative paths of other publishers' packages. Only bootstrap
# an empty ABI when no metadata is present in the bucket.
catalog_state() {
    quiet "list catalog" aws --endpoint-url "$EHWS_S3_ENDPOINT" s3api list-objects-v2 \
        --bucket "$EHWS_S3_BUCKET" --prefix "${prefix}/" --delimiter / \
        --query 'Contents[].[Key,ETag]' --output text
    cat "$work/out"
}
before=$(catalog_state)
if [ -n "$before" ] && [ "$before" != None ]; then
    quiet "refresh catalog" client update -fr ehws
    quiet "list catalog packages" client rquery -U -r ehws '%n'
    cp "$work/out" "$work/names"
    while read -r name; do
        if [ -n "$name" ] && [ "$name" != "$target" ]; then
            quiet "fetch catalog package" client fetch -Uy -r ehws -o "$work/root" "$name"
        fi
    done < "$work/names"
fi

# Publish immutable package paths before replacing the catalog.
path="builds/${CIRCLE_SHA1}-${CIRCLE_BUILD_NUM}/${package##*/}"
mkdir -p "$work/root/${path%/*}"
cp "$package" "$work/root/$path"
quiet "build catalog" pkg repo -o "$work/catalog" "$work/root"
quiet "upload package" aws --endpoint-url "$EHWS_S3_ENDPOINT" \
    s3 cp --only-show-errors "$package" "${dest}/${path}"
quiet "download published package" curl -fsSL --retry 3 \
    "${repo_url}/${path}" -o "$work/fetched.pkg"
cmp "$package" "$work/fetched.pkg"

cd "$checkout"
quiet "resolve main" git -c safe.directory="$checkout" ls-remote --exit-code origin refs/heads/main
head_ref=$(cat "$work/out")
if [ "${head_ref%%[[:space:]]*}" != "$CIRCLE_SHA1" ]; then
    printf 'main moved; left the catalog unchanged\n'
    exit 0
fi

cd "$work"
after=$(catalog_state)
test "$before" = "$after"
for file in meta meta.conf packagesite.pkg data.pkg; do
    quiet "upload ${file}" aws --endpoint-url "$EHWS_S3_ENDPOINT" \
        s3 cp --only-show-errors "$work/catalog/$file" "${dest}/${file}"
done

quiet "refresh published catalog" client update -fr ehws
quiet "query published version" client rquery -U -r ehws '%n-%v' "$target"
actual=$(cat "$work/out")
test "$actual" = "$expected"
printf 'published %s\n' "$expected"
