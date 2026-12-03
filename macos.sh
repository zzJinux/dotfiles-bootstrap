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
while [[ $# -gt 0 ]]; do
  case "$1" in
    --read-token) read_token=1 ;;
    --auth-check) auth_check=1 ;;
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
  GITHUB_TOKEN=$(device_token)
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
