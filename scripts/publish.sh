#!/usr/bin/env bash
# Publishes every Minecraft version of lattice to https://bllry.com/maven over SSH.
#
#   MAVEN_SSH_TARGET  required, e.g. user@host
#   MAVEN_SSH_KEY     optional, path to the SSH private key
#
# See "Releasing" in README.md.
set -euo pipefail

readonly REMOTE_DIR=/usr/local/maven
readonly PUBLIC_URL=https://bllry.com/maven
readonly STAGING=build/maven

die() {
	echo "error: $*" >&2
	exit 1
}

cd "$(dirname "${BASH_SOURCE[0]}")/.."

[[ -n "${MAVEN_SSH_TARGET:-}" ]] || die "set MAVEN_SSH_TARGET, e.g. user@host"
if [[ -n "${MAVEN_SSH_KEY:-}" ]]; then
	[[ -f "$MAVEN_SSH_KEY" ]] || die "MAVEN_SSH_KEY is not a file: $MAVEN_SSH_KEY"
	export RSYNC_RSH="ssh -i '$MAVEN_SSH_KEY' -o IdentitiesOnly=yes"
fi

changes=$(git status --porcelain)
[[ -z "$changes" ]] || die "the git tree is dirty; commit or stash first:"$'\n'"$changes"

version=$(sed -n 's/^mod_version=//p' gradle.properties)
[[ -n "$version" ]] || die "no mod_version in gradle.properties"
group=$(sed -n 's/^maven_group=//p' gradle.properties)
[[ -n "$group" ]] || die "no maven_group in gradle.properties"
group_path=${group//.//}

# Start from the live repository so Gradle adds to each maven-metadata.xml
# instead of replacing it with one that only lists the new version.
unset MAVEN_URL
rm -rf "$STAGING"
mkdir -p "$STAGING"
echo "Pulling the live repository into $STAGING/"
rsync -rt "$MAVEN_SSH_TARGET:$REMOTE_DIR/" "$STAGING/"

shopt -s nullglob
live=("$STAGING/$group_path"/lattice-*/maven-metadata.xml)
((${#live[@]})) || die "no lattice artifacts in the pulled repository; refusing to overwrite its metadata"
for metadata in "${live[@]}"; do
	artifact_dir=$(dirname "$metadata")
	if [[ -e "$artifact_dir/$version" ]] || grep -qF "<version>$version</version>" "$metadata"; then
		die "$(basename "$artifact_dir") $version is already published; bump mod_version"
	fi
done

./gradlew build publishAllPublicationsToBllryRepository

# Only artifacts built now: the server may also hold ones for dropped Minecraft versions.
artifacts=()
for dir in "$STAGING/$group_path"/lattice-*/"$version"; do
	artifacts+=("$(basename "$(dirname "$dir")")")
done
((${#artifacts[@]})) || die "Gradle published no lattice artifacts for $version"

echo
echo "Will upload lattice $version (${artifacts[*]}):"
rsync -rtn --itemize-changes "$STAGING/" "$MAVEN_SSH_TARGET:$REMOTE_DIR/"
echo
read -r -p "Upload to $PUBLIC_URL? [y/N] " answer || die "no confirmation; nothing uploaded"
[[ "$answer" == [yY] || "$answer" == [yY][eE][sS] ]] || die "cancelled; nothing uploaded"

rsync -rt "$STAGING/" "$MAVEN_SSH_TARGET:$REMOTE_DIR/"

echo "Checking $PUBLIC_URL"
missing=0
for artifact in "${artifacts[@]}"; do
	url="$PUBLIC_URL/$group_path/$artifact/maven-metadata.xml"
	if metadata=$(curl -fsS --retry 3 --max-time 30 "$url") &&
		[[ "$metadata" == *"<version>$version</version>"* ]]; then
		echo "  ok       $artifact $version"
	else
		echo "  MISSING  $artifact $version ($url)" >&2
		missing=1
	fi
done
((missing == 0)) || die "files were uploaded, but the new version is not visible everywhere"

echo
echo "Published lattice $version. Now snapshot it on the server:"
echo "  doas zfs snapshot zroot/maven@$version"
