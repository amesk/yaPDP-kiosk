#!/usr/bin/env bash
set -euo pipefail

# First-time deployment bootstrap for a dedicated Ubuntu 24.04 museum kiosk.
# Run either way; root privileges are acquired automatically:
#   bash instant-setup.sh
#   wget -O - https://raw.githubusercontent.com/amesk/yaPDP-kiosk/master/instant-setup.sh | bash
#
# Refs are deliberately pinned. Update them only after validating a new release.

if [[ "$#" -gt 0 ]]; then
  case "$1" in
    -h|--help)
      cat <<'USAGE'
Usage: bash instant-setup.sh
       wget -O - <url>/instant-setup.sh | bash

The setup wizard uses dialog. Installation progress is shown in the
terminal; detailed command output is saved to the log.
USAGE
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; echo "Usage: bash $0" >&2; exit 2 ;;
  esac
fi

# Repository URLs and refs are editable in the dialog or overridable through the environment.
YAPDP_REPO_URL="${YAPDP_REPO_URL:-https://github.com/amesk/yaPDP.git}"
KIOSK_REPO_URL="${KIOSK_REPO_URL:-https://github.com/amesk/yaPDP-kiosk.git}"
# Keep known-good revisions pinned by default. Forks can override the refs too.
YAPDP_REF="${YAPDP_REF:-master}"

# When this bootstrap was piped from a raw GitHub branch URL, use that same
# branch for the installer repository unless the operator explicitly overrides
# KIOSK_REF. Otherwise a feature-branch bootstrap could silently download the
# child installer and its libraries from master.
if [[ -z "${KIOSK_REF:-}" && "${YAPDP_BOOTSTRAP_URL:-}" =~ ^https://raw\.githubusercontent\.com/[^/]+/[^/]+/refs/heads/(.+)/instant-setup\.sh$ ]]; then
  KIOSK_REF="${BASH_REMATCH[1]}"
fi
KIOSK_REF="${KIOSK_REF:-master}"
readonly INSTALL_ROOT="/opt/yapdp-exhibit"

KIOSK_USER="${KIOSK_USER:-yapdp-kiosk}"
IDLE_TIMEOUT="${IDLE_TIMEOUT:-180}"
IDLE_REDIRECT="${IDLE_REDIRECT:-/}"
# Optional raw query fragment appended to the pdp11.html launch URL, for
# example "fullscreen-button=off"; empty means no extra parameters.
PDP11_EXTRA_PARAMS="${PDP11_EXTRA_PARAMS:-fullscreen-button=off&screenshot-button=off}"
INSTALL_PLYMOUTH="${INSTALL_PLYMOUTH:-1}"

# Escalate before any privileged phase: every step below expects root, so a
# regular user is re-executed through sudo inside a single privileged process.
# The script is never left to the operator to save by hand: it re-opens its own
# file when one exists, and fetches its own URL when it was piped into bash.
if [[ "$EUID" -ne 0 ]]; then
  if ! command -v sudo >/dev/null 2>&1; then
    echo "Root privileges are required and sudo is not installed." >&2
    echo "Re-run as root, for example: su -c 'bash $0'" >&2
    exit 1
  fi

  # Guard against an endless retry loop if sudo does not deliver root.
  if [[ "${YAPDP_BOOTSTRAP_ESCALATED:-0}" == "1" ]]; then
    echo "Privilege escalation did not take effect; aborting instead of retrying." >&2
    exit 1
  fi

  # sudo resets the environment, so forward only the documented overrides.
  escalate_env=(YAPDP_BOOTSTRAP_ESCALATED=1)
  for escalate_var in YAPDP_REPO_URL KIOSK_REPO_URL YAPDP_REF KIOSK_REF \
                      KIOSK_USER IDLE_TIMEOUT IDLE_REDIRECT PDP11_EXTRA_PARAMS \
                      INSTALL_PLYMOUTH NONINTERACTIVE; do
    if [[ -n "${!escalate_var:-}" ]]; then
      escalate_env+=("$escalate_var=${!escalate_var}")
    fi
  done

  # Prefer re-running the very file that is on disk (saved or cloned copy).
  escalate_script=""
  if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
    escalate_script="$(readlink -f -- "${BASH_SOURCE[0]}" 2>/dev/null || true)"
    [[ -f "$escalate_script" && -r "$escalate_script" ]] || escalate_script=""
  fi

  if [[ -n "$escalate_script" ]]; then
    printf 'Root privileges are required; re-running %s through sudo...\n' "$escalate_script" >&2
    exec sudo -- env "${escalate_env[@]}" bash "$escalate_script" "$@"
  fi

  # Piped start (wget -O - ... | bash): there is no file to re-open, so derive
  # the download URL from the repository settings and fetch the same script as root.
  escalate_url="${YAPDP_BOOTSTRAP_URL:-}"
  if [[ -z "$escalate_url" ]]; then
    case "$KIOSK_REPO_URL" in
      https://github.com/*)
        escalate_repo="${KIOSK_REPO_URL#https://github.com/}"
        escalate_repo="${escalate_repo%.git}"
        escalate_url="https://raw.githubusercontent.com/${escalate_repo}/${KIOSK_REF}/instant-setup.sh"
        ;;
    esac
  fi
  if [[ -z "$escalate_url" ]]; then
    echo "Root privileges are required and this script was piped into bash, so it cannot re-run itself." >&2
    echo "Set YAPDP_BOOTSTRAP_URL to its download URL, or run: wget -O - <url> | sudo bash" >&2
    exit 1
  fi

  printf 'Root privileges are required; fetching %s and continuing through sudo...\n' "$escalate_url" >&2
  exec sudo -- env "${escalate_env[@]}" YAPDP_BOOTSTRAP_URL="$escalate_url" \
    bash -c 'set -euo pipefail
      url="$1"; shift
      tmp="$(mktemp "${TMPDIR:-/tmp}/yapdp-setup.XXXXXXXX.sh")"
      trap "rm -f -- \$tmp" EXIT
      if command -v wget >/dev/null 2>&1; then
        wget -q -O "$tmp" "$url"
      elif command -v curl >/dev/null 2>&1; then
        curl -fsSL -o "$tmp" "$url"
      else
        echo "Neither wget nor curl is available to download $url" >&2
        exit 1
      fi
      bash "$tmp" "$@"' _ "$escalate_url" "$@"
fi

# Keep the console clean; all command output is retained in a per-run log.
LOG_DIR="/var/log/yapdp-kiosk"
umask 027
install -d -m 0750 "$LOG_DIR"
chmod 0750 "$LOG_DIR"
LOG_FILE="$LOG_DIR/bootstrap-$(date +%Y%m%d-%H%M%S-%N).log"
export YAPDP_INSTALL_LOG="$LOG_FILE"
exec > >(tee -a "$LOG_FILE" >/dev/tty) 2>&1
echo "===== yaPDP kiosk bootstrap started: $(date --iso-8601=seconds) ====="
echo "Log file: $LOG_FILE"

# Restore normal terminal attributes and colours before clearing the screen.
# dialog may leave its blue background active; clearing without resetting the
# colour pair simply paints the old background again.
yapdp_reset_terminal() {
  local tty="/dev/tty"
  [[ -w "$tty" ]] || return 0

  {
    if command -v tput >/dev/null 2>&1; then
      tput sgr0 2>/dev/null || printf '\033[0m'
      tput op 2>/dev/null || printf '\033[39;49m'
      tput clear 2>/dev/null || printf '\033[H\033[2J\033[3J'
    else
      printf '\033[0m\033[39;49m\033[H\033[2J\033[3J'
    fi
  } > "$tty" 2>/dev/null || true
}

# Run dialog without allowing installer output to remain visible behind it.
# Preserve dialog's stdout (notably --stdout form/menu results) and exit status.
yapdp_dialog() {
  local status=0
  dialog "$@" || status=$?
  yapdp_reset_terminal
  return "$status"
}

STAGE_DIR=""

cleanup() {
  local reason="${1:-exit}"

  if [[ "$reason" == "interrupt" ]]; then
    # Do not let the EXIT trap run a second time after handling SIGINT.
    trap - INT TERM EXIT

    if [[ "${NONINTERACTIVE:-0}" != "1" && -r /dev/tty && -w /dev/tty ]] \
       && command -v dialog >/dev/null 2>&1; then
      yapdp_dialog --title "yaPDP Museum Kiosk Setup" --msgbox \
        "Installation was interrupted.\\n\\nNo further installation steps will be run.\\n\\nThe detailed log is saved at:\\n$LOG_FILE" \
        10 78 </dev/tty >/dev/tty 2>&1 || true
      yapdp_reset_terminal
    else
      printf '\\nInstallation interrupted. Log: %s\\n' "$LOG_FILE" > /dev/tty 2>/dev/null || true
    fi

    if [[ -n "${STAGE_DIR:-}" && -d "$STAGE_DIR" ]]; then
      rm -rf -- "$STAGE_DIR"
    fi
    exit 130
  fi

  if [[ -n "${STAGE_DIR:-}" && -d "$STAGE_DIR" ]]; then
    rm -rf -- "$STAGE_DIR"
  fi
}

trap 'cleanup interrupt' INT
trap cleanup EXIT

show_phase() {
  local percent="$1" title="$2"
  local width=32 filled empty bar
  filled=$((percent * width / 100))
  empty=$((width - filled))
  printf -v bar '%*s' "$filled" ''
  bar="${bar// /#}"
  printf -v bar '%-*s' "$width" "$bar"
  printf '[%3d%%] %s\n' "$percent" "$title"
}


run_command() {
  local message="$1"
  shift
  printf '\n==> %s\n' "$message"
  "$@"
}

# Package-manager output is useful for diagnostics but too noisy for the
# operator-facing kiosk setup. Keep it in the log and surface details on error.
run_logged_command() {
  local message="$1"
  shift
  printf '\n==> %s\n' "$message"
  if "$@" >> "$LOG_FILE" 2>&1; then
    printf '%s completed.\n' "$message"
  else
    local status=$?
    printf 'ERROR: %s failed (exit %s).\n' "$message" "$status" >&2
    printf 'Last lines from the installation log:\n' >&2
    tail -n 25 "$LOG_FILE" >&2 || true
    return "$status"
  fi
}

download_chrome() {
  local output="$1"
  local url="$2"
  local attempt status=0
  local -a curl_args=(
    --fail --location --show-error --progress-bar
    --connect-timeout 60
    --speed-time 90 --speed-limit 1024
    --continue-at - --output "$output"
  )

  # Keep partial data between attempts; curl resumes from the last received byte.
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    echo "Downloading Google Chrome Stable (attempt $attempt of 10)..."
    if curl "${curl_args[@]}" "$url"; then
      return 0
    else
      status=$?
    fi

    if (( attempt < 10 )); then
      echo "Chrome download attempt failed (exit $status). Retaining partial data and retrying in 5 seconds..."
      sleep 5
    fi
  done

  echo "ERROR: Could not download Google Chrome after 10 attempts." >&2
  echo "Any partial download has been retained at: $output" >&2
  return "$status"
}

trap 'status=$?; line=$LINENO; command=$BASH_COMMAND; echo "ERROR: exit $status at line $line: $command"; echo "Installation log: $LOG_FILE"; if [[ -r /dev/tty && -w /dev/tty ]] && command -v dialog >/dev/null 2>&1; then yapdp_dialog --title "yaPDP Kiosk Setup — Error" --msgbox "Installation failed (exit code $status).\\n\\nDetailed log:\\n$LOG_FILE" 10 78 </dev/tty >/dev/tty 2>&1 || true; else echo "Installation failed. Log: $LOG_FILE" >&2; fi' ERR

if [[ ! -r /etc/os-release ]]; then
  echo "Cannot identify the operating system." >&2
  exit 1
fi
. /etc/os-release
if [[ "${ID:-}" != "ubuntu" || "${VERSION_ID:-}" != "24.04" ]]; then
  echo "This bootstrap supports Ubuntu 24.04 only." >&2
  exit 1
fi

if [[ -e "$INSTALL_ROOT" ]]; then
  echo "$INSTALL_ROOT already exists; refusing to overwrite an existing installation." >&2
  echo "Move it aside or remove it deliberately before a fresh installation." >&2
  exit 1
fi

if ! dpkg-query -W -f='${Status}' ubuntu-desktop 2>/dev/null | grep -q "install ok installed" \
   && ! dpkg-query -W -f='${Status}' ubuntu-desktop-minimal 2>/dev/null | grep -q "install ok installed"; then
  echo "Install Ubuntu 24.04 Desktop first; this script does not install or repartition an operating system." >&2
  exit 1
fi

if ! dpkg-query -W -f='${Status}' gdm3 2>/dev/null | grep -q "install ok installed"; then
  echo "GNOME Display Manager (gdm3) is required. Install Ubuntu Desktop with its default display manager first." >&2
  exit 1
fi

# The welcome screen and settings wizard both use dialog. Prepare it
# quietly: package-manager output belongs in the detailed log, not on the
# museum operator's screen. Only expose diagnostics if preparation fails.
if [[ "${NONINTERACTIVE:-0}" != "1" && -r /dev/tty && -w /dev/tty ]] &&
   ! command -v dialog >/dev/null 2>&1; then
  printf '\nPreparing the setup wizard... please wait.\n' > /dev/tty

  if {
    apt-get -o DPkg::Lock::Timeout=300 update &&
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y dialog
  } >> "$LOG_FILE" 2>&1; then
    printf 'Setup wizard is ready.\n' > /dev/tty
  else
    {
      printf '\nERROR: Could not prepare the setup wizard.\n'
      printf 'The installer cannot continue interactively.\n\n'
      printf 'Detailed log: %s\n\n' "$LOG_FILE"
      printf '%s\n' 'Last lines from the log:'
      tail -n 25 "$LOG_FILE" 2>/dev/null || true
      printf '\nPress Enter to exit. '
    } > /dev/tty
    IFS= read -r _ < /dev/tty || true
    exit 1
  fi
fi

show_welcome() {
  [[ "${NONINTERACTIVE:-0}" == "1" || ! -r /dev/tty || ! -w /dev/tty ]] && return 0
  yapdp_dialog --title "yaPDP Museum Kiosk Setup" --no-collapse --msgbox \
    "This installer will prepare this Ubuntu 24.04 computer as a dedicated, full-screen museum exhibit.\n\nIt will configure:\n  • Google Chrome and the GNOME Kiosk session\n  • yaPDP and the kiosk presentation files\n  • A local web server and automatic kiosk login\n\nExisting files under /opt/yapdp-exhibit will not be overwritten.\n\nDetailed installation output is saved to:\n$LOG_FILE\n\nSelect OK to configure the installation, or Cancel to abort." \
    20 78 </dev/tty >/dev/tty 2>&1
}

show_welcome

# Collect kiosk-specific settings before downloading or changing the system.
# NONINTERACTIVE=1 skips the UI and uses environment variables/defaults.
if [[ "${NONINTERACTIVE:-0}" != "1" && -r /dev/tty && -w /dev/tty ]]; then
  edit_repositories() {
    local values status
    if values="$(yapdp_dialog --stdout --title "Setup Wizard — 1/3: Repositories" \
      --extra-button --extra-label "Back" \
      --form "Choose the repository locations and exact revisions to install.\nYou can return to this menu and revise any section before installation." \
      19 82 8 \
      "yaPDP URL:"       1 1 "$YAPDP_REPO_URL" 1 20 58 256 \
      "yaPDP REF:"       3 1 "$YAPDP_REF"       3 20 58 256 \
      "Kiosk URL:"       5 1 "$KIOSK_REPO_URL"  5 20 58 256 \
      "Kiosk REF:"       7 1 "$KIOSK_REF"      7 20 58 256 \
      </dev/tty 2>/dev/tty)"; then
      mapfile -t fields <<< "$values"
      if (( ${#fields[@]} != 4 )); then
        echo "Could not read all repository settings from the wizard." >&2
        return 2
      fi
      YAPDP_REPO_URL="${fields[0]}"
      YAPDP_REF="${fields[1]}"
      KIOSK_REPO_URL="${fields[2]}"
      KIOSK_REF="${fields[3]}"
      return 0
    else
      status=$?
      [[ "$status" -eq 3 ]] && return 1
      return 2
    fi
  }

  edit_visitor_experience() {
    local values status
    if values="$(yapdp_dialog --stdout --title "Setup Wizard — 2/3: Visitor experience" \
      --extra-button --extra-label "Back" \
      --form "Configure when the exhibit returns to its presentation screen.\nOptional extra pdp11.html query parameters, for example fullscreen-button=off." \
      16 82 7 \
      "Idle timeout (seconds; 0 disables):" 1 1 "$IDLE_TIMEOUT"       1 38 12 10 \
      "Return URL:"                          3 1 "$IDLE_REDIRECT"      3 38 40 512 \
      "Extra pdp11.html params:"             5 1 "$PDP11_EXTRA_PARAMS" 5 38 40 256 \
      </dev/tty 2>/dev/tty)"; then
      mapfile -t fields <<< "$values"
      # Command substitution strips trailing newlines, so an empty last field
      # disappears; restore the expected field count before validating it.
      while (( ${#fields[@]} < 3 )); do
        fields+=("")
      done
      if (( ${#fields[@]} != 3 )); then
        echo "Could not read visitor-experience settings from the wizard." >&2
        return 2
      fi
      IDLE_TIMEOUT="${fields[0]}"
      IDLE_REDIRECT="${fields[1]}"
      PDP11_EXTRA_PARAMS="${fields[2]:-}"
      return 0
    else
      status=$?
      [[ "$status" -eq 3 ]] && return 1
      return 2
    fi
  }

  edit_boot_appearance() {
    local status
    if yapdp_dialog --title "Setup Wizard — 3/3: Boot appearance" --yesno \
      "Install the yaPDP PDP-11/70 Plymouth boot splash?\n\nThis changes the system boot theme and rebuilds initramfs.\nYou can also install it later from plymouth/install.sh." \
      12 78 </dev/tty >/dev/tty 2>&1; then
      INSTALL_PLYMOUTH=1
      return 0
    else
      status=$?
      if [[ "$status" -eq 1 ]]; then
        INSTALL_PLYMOUTH=0
        return 0
      fi
      [[ "$status" -eq 255 ]] && return 1
      return 2
    fi
  }

  while true; do
    if choice="$(yapdp_dialog --stdout --title "yaPDP Museum Kiosk Setup — Configuration Wizard" \
      --menu "Select a section to configure. You can revisit any section before starting the installation." \
      17 82 6 \
      "repositories" "Repository URLs and pinned revisions" \
      "visitor"      "Visitor inactivity and return screen" \
      "boot"         "Optional Plymouth boot splash" \
      "review"       "Review all settings and start installation" \
      </dev/tty 2>/dev/tty)"; then
      case "$choice" in
        repositories)
          if edit_repositories; then :; else status=$?; (( status == 1 )) || exit 1; fi
          ;;
        visitor)
          if edit_visitor_experience; then :; else status=$?; (( status == 1 )) || exit 1; fi
          ;;
        boot)
          if edit_boot_appearance; then :; else status=$?; (( status == 1 )) || exit 1; fi
          ;;
        review)
          review_text="yaPDP repository:\n$YAPDP_REPO_URL\nREF: $YAPDP_REF\n\nyaPDP-kiosk repository:\n$KIOSK_REPO_URL\nREF: $KIOSK_REF\n\nInactivity timeout: $IDLE_TIMEOUT seconds\nReturn URL: $IDLE_REDIRECT\nExtra pdp11.html params: ${PDP11_EXTRA_PARAMS:-(none)}\nPlymouth boot splash: $([[ "$INSTALL_PLYMOUTH" == "1" ]] && echo "Yes" || echo "No")\n\nStart installation with these settings?"
          if yapdp_dialog --title "Setup Wizard — Review" --yesno "$review_text" 22 82 </dev/tty >/dev/tty 2>&1; then
            break
          else
            status=$?
            [[ "$status" -eq 1 ]] && continue
            exit 1
          fi
          ;;
      esac
    else
      echo "Installation cancelled." >&2
      exit 1
    fi
  done
fi

show_phase 0 "Settings confirmed. Preparing the installation..."

if [[ "$INSTALL_PLYMOUTH" != "0" && "$INSTALL_PLYMOUTH" != "1" ]]; then
  echo "INSTALL_PLYMOUTH must be 0 (disabled) or 1 (enabled)." >&2
  exit 1
fi
if [[ -z "$YAPDP_REPO_URL" || "$YAPDP_REPO_URL" =~ [[:space:]] ||
      -z "$KIOSK_REPO_URL" || "$KIOSK_REPO_URL" =~ [[:space:]] ]]; then
  echo "Repository URLs must be non-empty and contain no whitespace." >&2
  exit 1
fi
if [[ -z "$YAPDP_REF" || "$YAPDP_REF" =~ [[:space:]] ||
      -z "$KIOSK_REF" || "$KIOSK_REF" =~ [[:space:]] ]]; then
  echo "Repository refs must be non-empty and contain no whitespace." >&2
  exit 1
fi
if [[ ! "$IDLE_TIMEOUT" =~ ^[0-9]+$ ]] || (( IDLE_TIMEOUT > 2147483 )); then
  echo "IDLE_TIMEOUT must be an integer from 0 to 2147483 seconds." >&2
  exit 1
fi
# Validate the optional extra parameters even when the idle hand-off is
# disabled, and write the sanitized fragment back into the environment.
PDP11_EXTRA_PARAMS="$(python3 - "$IDLE_TIMEOUT" "$IDLE_REDIRECT" "${PDP11_EXTRA_PARAMS:-}" <<'PY'
from urllib.parse import parse_qsl, urlsplit
import re
import sys

timeout = int(sys.argv[1])
redirect = sys.argv[2].strip()
extra = sys.argv[3].strip().lstrip("?&")

RESERVED_KEYS = {"idle-timeout", "idle-redirect", "onboarding"}
ALLOWED_CHARS = re.compile(r"^[A-Za-z0-9._~%!$&'()*+,;=:@/?-]+$")
if extra:
    if len(extra) > 256:
        raise SystemExit("PDP11_EXTRA_PARAMS must be at most 256 characters.")
    if not ALLOWED_CHARS.match(extra):
        raise SystemExit("PDP11_EXTRA_PARAMS may contain only URL query characters "
                         "(letters, digits, and -._~%!$&'()*+,;=:@/?).")
    if re.search(r"%(?![0-9A-Fa-f]{2})", extra):
        raise SystemExit("PDP11_EXTRA_PARAMS contains an invalid percent-escape.")
    pairs = parse_qsl(extra, keep_blank_values=True)
    if not pairs or any(not key for key, _ in pairs):
        raise SystemExit("PDP11_EXTRA_PARAMS must be a list of name=value pairs.")
    duplicates = RESERVED_KEYS.intersection(key for key, _ in pairs)
    if duplicates:
        raise SystemExit("PDP11_EXTRA_PARAMS must not redefine: " + ", ".join(sorted(duplicates)))

if timeout > 0:
    if not redirect or any(ord(char) < 32 for char in redirect):
        raise SystemExit("IDLE_REDIRECT must be a non-empty URL without control characters.")
    parsed = urlsplit(redirect)
    if parsed.scheme and parsed.scheme.lower() not in ("http", "https"):
        raise SystemExit("IDLE_REDIRECT must use HTTP(S), or be a relative URL.")
    if parsed.scheme.lower() in ("http", "https") and not parsed.netloc:
        raise SystemExit("IDLE_REDIRECT is missing a host.")

print(extra)
PY
)"

STAGE_DIR="$(mktemp -d /opt/.yapdp-exhibit.XXXXXX)"

show_phase 10 "Checking and installing Google Chrome..."

# Keep the Chrome package cache path available for cleanup after the
# executable has passed its post-installation version check.
CHROME_CACHE_DIR="/var/cache/yapdp-kiosk/downloads"

# Prefer the official Google Chrome Stable build for a predictable exhibit
# runtime. If it is absent, install Google's signed Debian package. Chromium
# may already be present, but is not silently substituted for Chrome.
if ! command -v google-chrome-stable >/dev/null 2>&1 \
   && ! command -v google-chrome >/dev/null 2>&1; then
  ARCH="$(dpkg --print-architecture)"
  if [[ "$ARCH" != "amd64" ]]; then
    echo "Google Chrome Stable is supported here on amd64 only (detected: $ARCH)." >&2
    echo "Install a supported Chrome build manually before continuing." >&2
    exit 1
  fi

  echo "Google Chrome Stable is not installed; installing the official Google .deb package."
  run_logged_command "Refreshing Ubuntu package lists" apt-get -o DPkg::Lock::Timeout=300 update
  run_logged_command "Installing download tools" env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y ca-certificates curl

  # Keep the download outside the temporary staging directory so an interrupted
  # bootstrap can resume it on the next run instead of downloading from zero.
  install -d -m 0750 "$CHROME_CACHE_DIR"
  CHROME_DEB="$CHROME_CACHE_DIR/google-chrome-stable_current_amd64.deb"
  CHROME_DEB_PART="${CHROME_DEB}.part"
  CHROME_URL="https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb"

  if [[ "$(dpkg-deb -f "$CHROME_DEB" Package 2>/dev/null || true)" != "google-chrome-stable" ]]; then
    rm -f "$CHROME_DEB"
    if [[ "$(dpkg-deb -f "$CHROME_DEB_PART" Package 2>/dev/null || true)" == "google-chrome-stable" ]]; then
      # The previous run may have completed the transfer but exited before publishing it.
      mv "$CHROME_DEB_PART" "$CHROME_DEB"
    else
      echo "Downloading Google Chrome; any existing partial download will be resumed."
      download_chrome "$CHROME_DEB_PART" "$CHROME_URL"
      if [[ "$(dpkg-deb -f "$CHROME_DEB_PART" Package 2>/dev/null || true)" != "google-chrome-stable" ]]; then
        echo "Downloaded file is incomplete or is not the expected google-chrome-stable Debian package." >&2
        echo "The partial download has been kept at $CHROME_DEB_PART for the next run." >&2
        exit 1
      fi
      mv "$CHROME_DEB_PART" "$CHROME_DEB"
    fi
  else
    echo "A valid cached Google Chrome package was found; skipping download."
  fi

  run_logged_command "Installing Google Chrome Stable" env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y "$CHROME_DEB"
fi

CHROME_BIN="$(command -v google-chrome-stable || command -v google-chrome || true)"
if [[ -z "$CHROME_BIN" ]]; then
  echo "Google Chrome installation did not provide the expected executable." >&2
  exit 1
fi
if ! "$CHROME_BIN" --version; then
  echo "Google Chrome is installed but failed its version check." >&2
  exit 1
fi

# The package is no longer needed once Chrome is installed and its executable
# has passed the version check. Keep the directory, but remove cached .deb and
# partial downloads. On any earlier failure these files remain available for
# the next installer run.
if [[ -d "$CHROME_CACHE_DIR" ]]; then
  find "$CHROME_CACHE_DIR" -mindepth 1 -maxdepth 1 -type f -delete
fi

show_phase 20 "Google Chrome is ready. Preparing repository download..."

if ! command -v git >/dev/null 2>&1; then
  run_logged_command "Refreshing Ubuntu package lists" apt-get -o DPkg::Lock::Timeout=300 update
  run_logged_command "Installing Git" env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y git ca-certificates
fi

fetch_git_with_progress() {
  local label="$1"
  local repository="$2"
  local ref="$3"
  local attempt status=0

  for attempt in 1 2 3; do
    echo "Fetching $label (attempt $attempt of 3)..."

    # The global tee sends git's complete progress output to the terminal and log.
    if GIT_TERMINAL_PROMPT=0 git -C "$repository" \
      -c http.connectTimeout=30 \
      fetch --progress --depth 1 origin "$ref"; then
      return 0
    else
      status=$?
    fi

    if (( attempt < 3 )); then
      echo "Fetch of $label failed (exit $status); retrying in 5 seconds."
      sleep 5
    fi
  done

  echo "ERROR: Could not fetch $label after 3 attempts." >&2
  return "$status"
}

fetch_pinned_repo() {
  local label="$1"
  local url="$2"
  local ref="$3"
  local destination="$4"
  git init -q "$destination"
  git -C "$destination" remote add origin "$url"
  fetch_git_with_progress "$label" "$destination" "$ref"
  git -C "$destination" checkout --quiet --detach FETCH_HEAD
}

show_phase 30 "Downloading pinned yaPDP and kiosk repositories..."
fetch_pinned_repo "yaPDP-kiosk" "$KIOSK_REPO_URL" "$KIOSK_REF" "$STAGE_DIR/yaPDP-kiosk"
fetch_pinned_repo "yaPDP" "$YAPDP_REPO_URL" "$YAPDP_REF" "$STAGE_DIR/yaPDP"

# Refuse obsolete kiosk revisions that still install a normal GNOME desktop
# with a Chrome autostart entry instead of the dedicated GNOME Kiosk session.
if ! grep -q 'gnome-kiosk-script-session' "$STAGE_DIR/yaPDP-kiosk/install/ubuntu-24.04.sh"; then
  echo "The selected KIOSK_REF does not contain the GNOME Kiosk Script Session installer."
  echo "Choose a newer yaPDP-kiosk ref; this revision would start a regular GNOME desktop."
  exit 1
fi
if [[ "$INSTALL_PLYMOUTH" == "1" && ! -f "$STAGE_DIR/yaPDP-kiosk/plymouth/install.sh" ]]; then
  echo "Plymouth was selected, but the selected KIOSK_REF has no Plymouth installer."
  exit 1
fi
echo "Selected yaPDP revision: $(git -C "$STAGE_DIR/yaPDP" rev-parse HEAD)"
echo "Selected yaPDP-kiosk revision: $(git -C "$STAGE_DIR/yaPDP-kiosk" rev-parse HEAD)"

# Keep the installed tree root-owned; the kiosk user only needs read access.
chown -R root:root "$STAGE_DIR"
find "$STAGE_DIR" -type d -exec chmod 0755 {} +
find "$STAGE_DIR" -type f -exec chmod a+r {} +

# Publish the complete tree only after both pinned checkouts succeeded.
if [[ -e "$INSTALL_ROOT" ]]; then
  echo "$INSTALL_ROOT appeared during setup; refusing to overwrite it." >&2
  exit 1
fi
mv "$STAGE_DIR" "$INSTALL_ROOT"
trap - EXIT

show_phase 50 "Repositories downloaded. Preparing kiosk installation..."
echo "Repositories installed at $INSTALL_ROOT."
show_phase 55 "Installing GNOME Kiosk, nginx and automatic login..."
echo "Starting the Ubuntu 24.04 kiosk installer..."
YAPDP_PROGRESS_BASE=55 YAPDP_PROGRESS_SPAN=40 \
  KIOSK_USER="$KIOSK_USER" IDLE_TIMEOUT="$IDLE_TIMEOUT" IDLE_REDIRECT="$IDLE_REDIRECT" \
  PDP11_EXTRA_PARAMS="$PDP11_EXTRA_PARAMS" \
  bash "$INSTALL_ROOT/yaPDP-kiosk/install/ubuntu-24.04.sh"

if [[ "$INSTALL_PLYMOUTH" == "1" ]]; then
  # Start the optional Plymouth phase on a clean terminal, not over the progress dialog.
  yapdp_reset_terminal
  show_phase 97 "Installing the optional Plymouth boot splash..."
  echo
  echo "Installing the optional yaPDP Plymouth boot splash..."
  # Keep the optional theme installer diagnostics in the log; its spinner writes directly to the terminal.
  if ! bash "$INSTALL_ROOT/yaPDP-kiosk/plymouth/install.sh" >> "$LOG_FILE" 2>&1; then
    echo "WARNING: Plymouth setup did not complete. The kiosk itself is installed; check the selected theme and initramfs before rebooting." >&2
    echo "You can inspect the error and retry later with:" >&2
    echo "  sudo bash $INSTALL_ROOT/yaPDP-kiosk/plymouth/install.sh" >&2
  fi
fi

show_phase 100 "Installation completed."
# Remove the progress screen before presenting the final operator instructions.
yapdp_reset_terminal
echo
echo "Initial setup is complete. Reboot to enter the kiosk account automatically."
echo "Detailed installation log: $LOG_FILE"
echo "Keep a separate administrator account for maintenance."
