#!/usr/bin/env bash
# Installs the newest build of this fork's features branch on a Linux x86_64
# server: waits for it if it's still running, then has the server download it.
#
#   scripts/install-features.sh [ssh host]     (default: vps)
#
# The server gets a link to that one file, which expires within minutes, never
# a GitHub login. The build has the API key in it, masked, and anyone signed in
# to GitHub could download it from a public fork, so it's deleted afterwards.
set -euo pipefail

host=${1:-vps}
repo=${TUIGRAM_FORK:-ldhnam/tuigram}

field() { gh run view "$run" -R "$repo" --json "$1" --jq ".$1"; }

run=$(gh run list -R "$repo" --workflow features.yml --branch features --limit 1 \
  --json databaseId --jq '.[0].databaseId // empty')
[ -n "$run" ] || { echo "No build of features yet: push to it first"; exit 1; }

commit=$(field headSha)
echo "Build of ${commit:0:7}: https://github.com/$repo/actions/runs/$run"
if [ "$(field status)" != completed ]; then
  echo "Still building, waiting…"
  gh run watch "$run" -R "$repo" --interval 15 > /dev/null
fi
result=$(field conclusion)
[ "$result" = success ] || { echo "The build ended as: $result"; exit 1; }

artifact=$(gh api "repos/$repo/actions/runs/$run/artifacts" \
  --jq '[.artifacts[] | select(.name == "tuigram-features" and (.expired | not)).id] | max // empty')
[ -n "$artifact" ] || {
  echo "This build was installed and deleted already, or is over a day old."
  echo "To build it again: gh run rerun $run -R $repo"
  exit 1
}

# Read from stdin, so the token isn't in the process list.
link=$(printf 'header = "Authorization: Bearer %s"\n' "$(gh auth token)" |
  curl -fsS -K - -o /dev/null -w '%{redirect_url}' \
    "https://api.github.com/repos/$repo/actions/artifacts/$artifact/zip")
[ -n "$link" ] || { echo "GitHub gave no link to the build"; exit 1; }

# The link goes in on stdin too, not on the server's command line.
printf '%s\n' "$link" | ssh "$host" '
  set -eu
  read -r link
  [ "$(uname -sm)" = "Linux x86_64" ] || { echo "This build is for Linux x86_64"; exit 1; }
  dir=$(mktemp -d)
  trap "rm -rf \"$dir\"" EXIT
  cd "$dir"
  printf "url = \"%s\"\n" "$link" | curl -fsSL --max-time 300 -K - -o build.zip
  unzip -q build.zip
  tar xzf tuigram.tar.gz
  ./tuigram --version > /dev/null
  bin=$HOME/.local/bin/tuigram
  mkdir -p "$HOME/.local/bin"
  [ ! -e "$bin" ] || cp -p "$bin" "$bin.bak"
  install -m 0755 tuigram "$bin"
  echo "Installed $("$bin" --version) in $bin"
  if pgrep -x tuigram > /dev/null; then
    echo "tuigram is running: quit and start it again for the new one"
  fi
'

# Older ones too: builds never installed, or built again since.
gh api "repos/$repo/actions/artifacts?name=tuigram-features&per_page=100" \
  --jq ".artifacts[].id | select(. <= $artifact)" |
  while read -r id; do
    gh api -X DELETE "repos/$repo/actions/artifacts/$id" < /dev/null
  done
echo "Deleted the build from GitHub, and any older one"
echo "To go back: ssh $host 'mv ~/.local/bin/tuigram.bak ~/.local/bin/tuigram'"
