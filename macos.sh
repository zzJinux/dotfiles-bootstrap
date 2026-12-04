#!/bin/bash
set +x
set -euo pipefail
umask 077

github_client_id='Iv23liOHkRwQwWBNiC2N'
github_client_id="${DOTFILES_GITHUB_APP_CLIENT_ID:-$github_client_id}"
repo_id=655262157
verification_url=https://github.com/login/device
installer_url='https://api.github.com/repos/zzJinux/dotfiles/contents/install.sh?ref=trunk'
checkout="$HOME/live/dotfiles"

fail() {
  printf 'dotfiles: %s\n' "$*" >&2
  exit 1
}

show_qr() {
  # Generated with qrencode -t UTF8 -m 4 https://github.com/login/device
  printf '\033[40;97m' >&2
  cat >&2 <<'QR'
█████████████████████████████████
█████████████████████████████████
████ ▄▄▄▄▄ █ ▀█▄█▀▄▄ █ ▄▄▄▄▄ ████
████ █   █ █ ▄█▄█▀▄█▀█ █   █ ████
████ █▄▄▄█ █▀█▀▄▀█▄▄ █ █▄▄▄█ ████
████▄▄▄▄▄▄▄█▄▀▄█ █ █ █▄▄▄▄▄▄▄████
████  ▀█ ▄▄▀█▀█▀██▀▀▀██▄▀ ▄ ▄████
████████▄▀▄▄██▀  █▄▄▄▄▄ ▄▄ ▀█████
████  ▀  █▄  ▀▄▀▄█▀ █ ▄▄▀▄▄ ▄████
███████▀ █▄▀█ ▀ ▀▄ ▄ ▀█  ▄ ▀█████
████▄▄▄▄▄▄▄█ █▀▀▄▀▀█ ▄▄▄ ▄▄██████
████ ▄▄▄▄▄ █▀█▄▄ ▄ █ █▄█ ▀▀█▀████
████ █   █ █▄ █  █▀▀▄   ▄▄  ▀████
████ █▄▄▄█ █▀ █▄▀█▀█▄  ▀▀ ▀ █████
████▄▄▄▄▄▄▄█▄█▄▄▄██▄██▄███▄▄▄████
█████████████████████████████████
█████████████████████████████████
QR
  printf '\033[0m' >&2
}

json_field() {
  /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null
}

broker_origin=https://dotfiles-auth.jinwook-jeong.workers.dev

show_pairing_qr() {
  local matrix="$1" width=0 row next top bottom col edge
  local -a rows=()
  while IFS= read -r row; do
    [[ "$row" =~ ^[01]{21,85}$ ]] || return 1
    if (( width == 0 )); then width=${#row}; fi
    (( ${#row} == width )) || return 1
    rows+=("$row")
  done <<<"$matrix"
  (( ${#rows[@]} == width )) || return 1

  printf -v edge '%*s' "$((width + 8))" ''
  edge="${edge// /█}"
  printf '\033[40;97m%s\n%s\n' "$edge" "$edge" >&2
  for ((row=0; row<width; row+=2)); do
    printf '████' >&2
    next=$((row+1))
    for ((col=0; col<width; col++)); do
      top="${rows[row]:col:1}"
      bottom=0
      if (( next < width )); then bottom="${rows[next]:col:1}"; fi
      case "$top$bottom" in
        00) printf '█' >&2 ;;
        01) printf '▀' >&2 ;;
        10) printf '▄' >&2 ;;
        11) printf ' ' >&2 ;;
      esac
    done
    printf '████\n' >&2
  done
  printf '%s\n%s\n\033[0m' "$edge" "$edge" >&2
}

pairing_token() {
  local response id key pairing_url qr label expiry deadline token failures=0
  response=$(curl --disable -fsS --connect-timeout 5 --max-time 12 \
    -X POST "$broker_origin/v1/pairings") || return 1
  id=$(json_field id <<<"$response") || return 1
  key=$(json_field key <<<"$response") || return 1
  pairing_url=$(json_field pairingUrl <<<"$response") || return 1
  label=$(json_field confirmation <<<"$response") || return 1
  expiry=$(json_field expiresIn <<<"$response") || return 1
  [[ "$id" =~ ^[a-f0-9]{32}$ && "$key" =~ ^[a-f0-9]{64}$ &&
    "$pairing_url" == "$broker_origin/pair/$id" &&
    "$label" =~ ^[0-9A-F]{6}$ && "$expiry" =~ ^[1-9][0-9]{0,2}$ ]] || return 1
  deadline=$((SECONDS + expiry))
  if [[ -t 2 ]]; then
    qr=$(json_field qr <<<"$response") && show_pairing_qr "$qr" || true
  fi
  printf '\nScan the QR or open %s on your phone.\n' "$pairing_url" >&2
  printf 'Check that the phone shows %s, then tap Approve this Mac. No code to type.\n' "$label" >&2

  while (( SECONDS + 2 < deadline )); do
    sleep 2
    if ! response=$(printf 'header = "Authorization: Bearer %s"\n' "$key" |
      curl --disable -fsS --connect-timeout 5 --max-time 12 --config - \
        -X POST "$broker_origin/v1/claim/$id"); then
      failures=$((failures + 1))
      (( failures < 3 )) || return 1
      continue
    fi
    failures=0
    token=$(json_field token <<<"$response" || true)
    if [[ "$token" =~ ^ghu_[a-zA-Z0-9_]+$ ]]; then
      printf '%s\n' "$token"
      return
    fi
    [[ "$(json_field status <<<"$response" || true)" == pending ]] || return 1
  done
  printf 'The phone approval expired.\n' >&2
  return 1
}

device_token() {
  [[ "$github_client_id" =~ ^[a-zA-Z0-9_]+$ ]] ||
    fail 'GitHub device sign-in needs the dotfiles GitHub App client ID. You can also rerun with --read-token.'
  local response device_code user_code interval expires deadline token status failures=0
  response=$(printf 'client_id=%s' "$github_client_id" |
    curl --disable -fsS --connect-timeout 10 --max-time 30 \
      -H 'Accept: application/json' --data @- https://github.com/login/device/code) ||
    fail 'Could not start GitHub sign-in. Check the connection and rerun.'
  device_code=$(json_field device_code <<<"$response" || true)
  user_code=$(json_field user_code <<<"$response" || true)
  interval=$(json_field interval <<<"$response" || true)
  expires=$(json_field expires_in <<<"$response" || true)
  [[ "$device_code" =~ ^[a-zA-Z0-9_-]+$ && "$user_code" =~ ^[A-Z0-9]{4}-[A-Z0-9]{4}$ &&
    "$interval" =~ ^[1-9][0-9]{0,3}$ && "$expires" =~ ^[1-9][0-9]{0,3}$ &&
    "$(json_field verification_uri <<<"$response" || true)" == "$verification_url" ]] ||
    fail 'GitHub did not return a device code. Check that device flow is enabled for the app.'
  deadline=$((SECONDS + expires))

  if [[ -t 2 ]]; then
    show_qr
  fi
  printf '\nOpen %s on your phone and enter %s.\nApprove the dotfiles app to continue.\n' \
    "$verification_url" "$user_code" >&2

  while (( SECONDS + interval < deadline )); do
    sleep "$interval"
    if ! response=$(printf 'client_id=%s&device_code=%s&grant_type=urn:ietf:params:oauth:grant-type:device_code&repository_id=%s' \
      "$github_client_id" "$device_code" "$repo_id" |
      curl --disable -fsS --connect-timeout 10 --max-time 30 \
        -H 'Accept: application/json' --data @- https://github.com/login/oauth/access_token); then
      failures=$((failures + 1))
      (( failures < 3 )) || fail 'Lost contact with GitHub. Check the connection and rerun.'
      continue
    fi
    failures=0
    token=$(json_field access_token <<<"$response" || true)
    if [[ -n "$token" ]]; then
      printf '%s\n' "$token"
      return
    fi

    status=$(json_field error <<<"$response" || true)
    case "$status" in
      authorization_pending) ;;
      slow_down) interval=$((interval + 5)) ;;
      access_denied) fail 'GitHub authorization was declined. Rerun when you are ready.' ;;
      expired_token|token_expired) break ;;
      *) fail 'GitHub sign-in failed. Check the app settings or rerun with --read-token.' ;;
    esac
  done
  fail 'The GitHub code expired. Rerun to get a new code.'
}

read_token=
auth_check=
device_code_only=
while [[ $# -gt 0 ]]; do
  case "$1" in
    --read-token) read_token=1 ;;
    --auth-check) auth_check=1 ;;
    --device-code) device_code_only=1 ;;
    *) break ;;
  esac
  shift
done

# Keep credentials out of child process environments until invoking the installer.
export -n GITHUB_TOKEN
if [[ -f "$checkout/install.sh" && -d "$checkout/.git" && -z "$auth_check" && -z "$read_token" ]]; then
  cd "$checkout"
  exec /bin/bash ./install.sh "$@"
fi

if [[ -n "$read_token" ]]; then
  [[ -t 0 ]] || fail '--read-token requires an interactive terminal.'
  printf 'GitHub read token: ' >&2
  IFS= read -rs GITHUB_TOKEN
  printf '\n' >&2
elif [[ -z "${GITHUB_TOKEN:-}" ]]; then
  if [[ -n "$device_code_only" ]]; then
    GITHUB_TOKEN=$(device_token)
  elif ! GITHUB_TOKEN=$(pairing_token); then
    printf 'Phone approval unavailable. Switching to GitHub device code.\n' >&2
    GITHUB_TOKEN=$(device_token)
  fi
fi
[[ "${GITHUB_TOKEN:-}" =~ ^[a-zA-Z0-9_]+$ ]] || fail 'Invalid GitHub token.'

staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
printf 'header = "Authorization: Bearer %s"\n' "$GITHUB_TOKEN" |
  curl --disable -fsS --retry 2 --connect-timeout 10 --max-time 30 --config - \
    -H 'Accept: application/vnd.github.raw+json' -o "$staging/install.sh" "$installer_url" ||
  fail 'Could not read the private dotfiles repository. Check the GitHub App installation or token access.'
if ! IFS= read -r first_line < "$staging/install.sh" || [[ "$first_line" != '#!'* ]]; then
  fail 'GitHub did not return a shell installer.'
fi
if [[ -n "$auth_check" ]]; then
  printf 'GitHub sign-in verified. Downloaded the private dotfiles installer.\n'
  exit 0
fi

DOTFILES="$checkout" GITHUB_TOKEN="$GITHUB_TOKEN" /bin/bash "$staging/install.sh" "$@"
