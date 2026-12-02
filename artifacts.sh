#!/usr/bin/env bash

# Operations on the ARTIFACTS of */Makefile, called by the Taskfile:
# artifacts.sh list|build DIR...|check|forget|clean|changed|mirror|verify

set -euo pipefail
shopt -s inherit_errexit

FTP_REMOTE_DIR_PREFIX=${FTP_REMOTE_DIR_PREFIX:-"www/downloads/dasharo/osfv-test-data"}
PUBLIC_URL="${PUBLIC_URL:-https://dl.3mdeb.com/dasharo/osfv-test-data}"

# Never record this clone in the git-annex branch, even if annex auto-initializes
git config annex.private true

makevar() {
  make -s --no-print-directory -C "$1" --eval "print-var: ; @echo \$($2)" print-var
}

# A failing $(...) in a for list goes unnoticed, so it is assigned first
list() {
  local dir artifacts artifact
  for dir in $(dirname */Makefile); do
    artifacts=$(makevar "$dir" ARTIFACTS)
    for artifact in $artifacts; do
      echo "$dir/$artifact"
    done
  done
}

key_hash() {
  local hash="${1#*--}"
  echo "${hash%%.*}"
}

# Whether the FTP serves an artifact
on_ftp() {
  local served rc=0
  served=$(curl -fsSL --retry 3 "${PUBLIC_URL}/$1" | sha256sum) || rc=$?
  case $rc in
    0) [ "${served%% *}" = "$(key_hash "$1")" ] ;;
    22) return 1 ;;
    *)
      echo "Cannot reach ${PUBLIC_URL}, curl exit code $rc" >&2
      exit 1
      ;;
  esac
}

# Whether the git-annex branch records the FTP URL of an artifact
in_annex() {
  local key
  key=$(git annex lookupkey "$1") || return 1
  git annex whereis --key="$key" 2>/dev/null | sed -n 's/^[[:space:]]*web: //p' | grep -xF "${PUBLIC_URL}/${key}" >/dev/null
}

build() {
  local dir artifacts artifact
  if [ $# -eq 0 ]; then
    set -- $(dirname */Makefile)
  fi
  for dir in "$@"; do
    artifacts=$(makevar "$dir" ARTIFACTS)
    for artifact in $artifacts; do
      make -B -C "$dir" "$artifact"
      git annex add "$dir/$artifact"
    done
  done
}

# Content lives only on the FTP, so the git-annex branch must record no repository
check() {
  local listed annexed repos
  listed=$(list)
  annexed=$(git annex find --include='*')
  diff -u --label ARTIFACTS --label annexed <(printf '%s\n' "$listed" | sort) <(printf '%s\n' "$annexed" | sort)
  if git cat-file -e git-annex:uuid.log 2>/dev/null; then
    repos=$(git show git-annex:uuid.log)
    if [ -n "$repos" ]; then
      echo "The git-annex branch records these repositories, run task forget:" >&2
      echo "$repos" >&2
      exit 1
    fi
  fi
}

forget() {
  local files file stray uuids uuid
  files=$(git annex find --include='*')
  for file in $files; do
    stray=$(stray_urls "$file")
    if [ -n "$stray" ]; then
      echo "$file has URLs other than its FTP URL, run task mirror without PUBLIC_URL set:" >&2
      echo "$stray" >&2
      exit 1
    fi
  done
  git cat-file -e git-annex:uuid.log 2>/dev/null || return 0
  uuids=$(git show git-annex:uuid.log | cut -d' ' -f1)
  for uuid in $uuids; do
    git annex dead "$uuid"
  done
  git annex forget --drop-dead --force
}

# Publish commits only artifacts, built from committed sources
clean() {
  local artifacts status path dirty=0
  artifacts=" $(list | tr '\n' ' ') "
  status=$(git status --porcelain --untracked-files=all)
  while read -r _ path; do
    if [ -n "$path" ] && [[ "$artifacts" != *" $path "* ]]; then
      echo "Not committed: $path" >&2
      dirty=1
    fi
  done <<<"$status"
  return "$dirty"
}

# Directories missing an artifact on the FTP, or whose Makefile or INPUTS changed
changed() {
  local files artifacts file dir dirartifacts artifact key inputs input
  local rebuilt=" " sources=() selected=()
  files=$(printf '%s' "${CI_PIPELINE_FILES:-[]}" | jq -r '.[]')
  artifacts=" $(list | tr '\n' ' ') "
  for file in $files; do
    if [[ "$artifacts" == *" $file "* ]]; then
      rebuilt+="${file%%/*} "
    else
      sources+=("$file")
    fi
  done
  for dir in $(dirname */Makefile); do
    dirartifacts=$(makevar "$dir" ARTIFACTS)
    for artifact in $dirartifacts; do
      if ! key=$(git annex lookupkey "$dir/$artifact") || ! on_ftp "$key"; then
        selected+=("$dir")
        continue 2
      fi
    done
    if [[ "$rebuilt" == *" $dir "* ]]; then
      continue
    fi
    inputs=$(makevar "$dir" INPUTS)
    for input in Makefile $inputs; do
      input=$(realpath -m --relative-to=. "$dir/$input")
      for file in "${sources[@]}"; do
        if [[ "$file" == "$input" || "$file" == "$input"/* ]]; then
          selected+=("$dir")
          continue 3
        fi
      done
    done
  done
  echo "${selected[*]}"
}

# Quote an lftp command argument, escaping \ and "
lftp_quote() {
  local s=${1//\\/\\\\}
  printf '"%s"' "${s//\"/\\\"}"
}

# URLs of an annexed file other than its FTP URL
stray_urls() {
  local key
  key=$(git annex lookupkey "$1")
  git annex whereis --key="$key" | sed -n 's/^[[:space:]]*web: //p' | { grep -vxF "${PUBLIC_URL}/${key}" || true; }
}

# For each artifact of the Makefiles, upload it as its key and record its FTP URL
mirror() {
  local dir files file key url object others other
  : "${FTP_DOMAIN:?}" "${FTP_LOGIN:?}" "${FTP_PASSWORD:?}"
  dir="${FTP_REMOTE_DIR_PREFIX:+$FTP_REMOTE_DIR_PREFIX/}"
  files=$(list)
  for file in $files; do
    if ! key=$(git annex lookupkey "$file"); then
      echo "$file is not in the annex, run task build" >&2
      exit 1
    fi
    url="${PUBLIC_URL}/${key}"
    if [[ "$key" != SHA256E-* ]]; then
      echo "$file has no checksum, run: git annex migrate --backend=SHA256E $file" >&2
      exit 1
    fi

    if on_ftp "$key"; then
      echo "$file is already on the FTP"
    else
      if ! object=$(git annex contentlocation "$key"); then
        echo "$file is neither on the FTP nor here, run task build DIR=${file%%/*}" >&2
        exit 1
      fi
      echo "Uploading $file"
      echo "Will put $(lftp_quote "$object") into $(lftp_quote "$dir")"
      # Password via the environment, so it reaches neither ps nor the log
      if ! LFTP_PASSWORD="$FTP_PASSWORD" lftp <<EOF
set net:max-retries 2
set net:timeout 30
open --env-password -u $(lftp_quote "$FTP_LOGIN") $(lftp_quote "$FTP_DOMAIN")
mkdir -p $(lftp_quote "$dir")
cd $(lftp_quote "$dir")
put $(lftp_quote "$object")
bye
EOF
      then
        echo "Uploading $file failed, check FTP_DOMAIN, FTP_LOGIN, FTP_PASSWORD and FTP_REMOTE_DIR_PREFIX" >&2
        exit 1
      fi

      echo "Verifying $url"
      if ! on_ftp "$key"; then
        echo "Uploading $file failed or $url does not serve it, check FTP_DOMAIN, FTP_LOGIN, FTP_PASSWORD and FTP_REMOTE_DIR_PREFIX" >&2
        exit 1
      fi
    fi

    if ! in_annex "$file"; then
      echo "Recording $url in the git-annex branch"
      git annex registerurl "$key" "$url"
    fi

    others=$(stray_urls "$file")
    for other in $others; do
      git annex rmurl "$file" "$other"
    done
  done
}

# Download each artifact of the Makefiles from the FTP as a clone does, with
# no fallback
verify() {
  local files file others failed=0
  files=$(list)
  for file in $files; do
    if ! git annex lookupkey "$file" >/dev/null; then
      echo "$file is not in the annex" >&2
      failed=1
    elif ! in_annex "$file"; then
      echo "$file has no FTP URL in the git-annex branch" >&2
      failed=1
    elif others=$(stray_urls "$file") && [ -n "$others" ]; then
      echo "$file has URLs other than its FTP URL:" >&2
      echo "$others" >&2
      failed=1
    elif ! git annex fsck --from web "$file"; then
      echo "$file does not download from the FTP" >&2
      failed=1
    fi
  done
  return "$failed"
}

"$@"
