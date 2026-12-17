#!/bin/sh
set -eu

test "$CIRCLE_BRANCH" = main
checkout=$PWD
test "$CIRCLE_SHA1" = "$(git -c safe.directory="$checkout" rev-parse HEAD)"
package=${1:?absolute path to the tested package}
test "$(pkg query -F "$package" '%q')" = FreeBSD:16:amd64
target=$(pkg query -F "$package" '%n')
expected=$(pkg query -F "$package" '%n-%v')
work=$(mktemp -d)
cd "$work"

export AWS_REQUEST_CHECKSUM_CALCULATION=when_required
export AWS_RESPONSE_CHECKSUM_VALIDATION=when_required
export AWS_CONFIG_FILE="$work/aws.conf"
aws configure set default.s3.addressing_style path
item=op://wgx2rapwlzs4rtuk3wa57u4jdu/ij4l64r7jg5j3zqjtyb5u26fo4
AWS_ACCESS_KEY_ID=$(op read "$item/s3AccessKey")
AWS_SECRET_ACCESS_KEY=$(op read "$item/s3SecretKey")
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
unset OP_SERVICE_ACCOUNT_TOKEN

prefix=FreeBSD:16:amd64/latest
url=https://packages.ehws.generic.business/$prefix
dest=s3://ehws-freebsd-packages/$prefix
export AWS_DEFAULT_REGION=us-east-1
upload() {
    aws --endpoint-url https://s3-seaweedfs.ehws.generic.business s3 cp --only-show-errors "$1" "$dest/$2"
}

mkdir db root catalog
client() {
    INSTALL_AS_USER=yes pkg -o PKG_DBDIR="$PWD/db" -R "$checkout/.circleci/repos" "$@"
}
# Retain the relative paths of other publishers' packages. Only bootstrap
# an empty ABI when no metadata is present in the bucket.
catalog_state() {
    aws --endpoint-url https://s3-seaweedfs.ehws.generic.business s3api list-objects-v2 \
        --bucket ehws-freebsd-packages --prefix "$prefix/" --delimiter / \
        --query 'Contents[].[Key,ETag]' --output text
}
before=$(catalog_state)
if [ -n "$before" ] && [ "$before" != None ]; then
    client update -fr ehws
    client rquery -U -r ehws '%n' > names
    while read -r name; do
        [ "$name" = "$target" ] || client fetch -Uy -r ehws -o "$PWD/root" "$name"
    done < names
fi

# Publish immutable package paths before replacing the catalog.
path="builds/$CIRCLE_SHA1-$CIRCLE_BUILD_NUM/${package##*/}"
mkdir -p "root/${path%/*}"
cp "$package" "root/$path"
pkg repo -o catalog root
upload "$package" "$path"
curl -fsSL --retry 3 "$url/$path" -o fetched.pkg
cmp "$package" fetched.pkg

cd "$checkout"
head=$(git -c safe.directory="$checkout" ls-remote --exit-code origin refs/heads/main)
[ "${head%%[[:space:]]*}" = "$CIRCLE_SHA1" ] || exit 0
cd "$work"
after=$(catalog_state)
test "$before" = "$after"
for file in meta meta.conf packagesite.pkg data.pkg; do
    upload "catalog/$file" "$file"
done

client update -fr ehws
test "$(client rquery -U -r ehws '%n-%v' "$target")" = "$expected"
