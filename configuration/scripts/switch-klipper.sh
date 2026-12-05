#!/bin/bash
# Switch the existing ~/klipper checkout between mainline Klipper and Kalico.
#
# Kalico is a drop-in fork of Klipper, so it is used "on top" of the installed
# Klipper: the same ~/klipper directory and ~/klippy-env are kept, only the git
# branch changes (Kalico docs, "Migrating from Klipper", option 3). Mainline
# Klipper stays available as local branch 'master' and can be restored at any time.
#
#   switch-klipper.sh status
#   switch-klipper.sh kalico  [--no-restart]
#   switch-klipper.sh klipper [--no-restart]
#
# Environment (all optional):
#   KLIPPER_DIR   default ~/klipper
#   KLIPPER_ENV   default ~/klippy-env
#   KALICO_REPO   default https://github.com/n00bsen/kalico.git (VoronOS fork)
#   KALICO_BRANCH default main
#   MOONRAKER_CONF default ~/printer_data/config/moonraker.conf
#   NO_PIP=1      skip the pip install into the klippy env

set -euo pipefail

KLIPPER_DIR="${KLIPPER_DIR:-$HOME/klipper}"
KLIPPER_ENV="${KLIPPER_ENV:-$HOME/klippy-env}"
KALICO_REPO="${KALICO_REPO:-https://github.com/n00bsen/kalico.git}"
KALICO_BRANCH="${KALICO_BRANCH:-main}"
MOONRAKER_CONF="${MOONRAKER_CONF:-$HOME/printer_data/config/moonraker.conf}"
STATE_FILE="${KLIPPER_DIR}/.git/voronos-switch-removed-links"
MARK_BEGIN="# >>> voronos kalico (switch-klipper.sh) >>>"
MARK_END="# <<< voronos kalico (switch-klipper.sh) <<<"

RESTART=1
ACTION="${1:-status}"
shift || true
for arg in "$@"; do
	case "${arg}" in
	--no-restart) RESTART=0 ;;
	*) echo "Unknown argument: ${arg}" >&2; exit 2 ;;
	esac
done

say() { echo -e "\n###### $1"; }
die() { echo "ERROR: $1" >&2; exit 1; }
git_k() { git -C "${KLIPPER_DIR}" "$@"; }

[[ -d "${KLIPPER_DIR}/.git" ]] || die "${KLIPPER_DIR} is not a git checkout"

current_flavor() {
	local url
	url="$(git_k remote get-url "$(git_k rev-parse --abbrev-ref '@{upstream}' 2>/dev/null | cut -d/ -f1)" 2>/dev/null || true)"
	if [[ "${url,,}" == *kalico* ]]; then echo kalico; else echo klipper; fi
}

show_status() {
	echo "directory : ${KLIPPER_DIR}"
	echo "branch    : $(git_k rev-parse --abbrev-ref HEAD)"
	echo "upstream  : $(git_k rev-parse --abbrev-ref '@{upstream}' 2>/dev/null || echo none)"
	echo "commit    : $(git_k log -1 --format='%h %ad %s' --date=short)"
	echo "flavor    : $(current_flavor)"
}

require_clean() {
	if [[ -n "$(git_k status --porcelain --untracked-files=no)" ]]; then
		git_k status --short --untracked-files=no >&2
		die "tracked files in ${KLIPPER_DIR} are modified; commit or stash them first"
	fi
}

# Untracked symlinks in klippy/extras and klippy/kinematics (klippy extensions
# registered by the RatOS configurator) would make git refuse the checkout when the
# target branch ships a tracked file of the same name (Kalico has its own
# gcode_shell_command.py). Remove only those colliding links and remember them.
remove_colliding_links() {
	local ref="$1" path
	: >"${STATE_FILE}"
	while IFS= read -r path; do
		[[ -L "${KLIPPER_DIR}/${path}" ]] || continue
		git_k ls-files --error-unmatch -- "${path}" &>/dev/null && continue
		echo "${path}	$(readlink "${KLIPPER_DIR}/${path}")" >>"${STATE_FILE}"
		rm -f "${KLIPPER_DIR:?}/${path}"
		echo "removed extension link ${path} (Kalico ships its own)"
	done < <(git_k ls-tree -r --name-only "${ref}" -- klippy/extras klippy/kinematics)
}

restore_removed_links() {
	[[ -s "${STATE_FILE}" ]] || return 0
	local path target
	while IFS=$'\t' read -r path target; do
		[[ -e "${KLIPPER_DIR}/${path}" || -L "${KLIPPER_DIR}/${path}" ]] && continue
		ln -s "${target}" "${KLIPPER_DIR}/${path}"
		echo "restored extension link ${path}"
	done <"${STATE_FILE}"
	rm -f "${STATE_FILE}"
}

install_requirements() {
	if [[ "${NO_PIP:-0}" == "1" ]]; then return 0; fi
	if [[ -x "${KLIPPER_ENV}/bin/pip" && -f "${KLIPPER_DIR}/scripts/klippy-requirements.txt" ]]; then
		say "Installing klippy requirements"
		"${KLIPPER_ENV}/bin/pip" install -r "${KLIPPER_DIR}/scripts/klippy-requirements.txt"
		"${KLIPPER_ENV}/bin/python" -m compileall "${KLIPPER_DIR}/klippy" >/dev/null || true
	else
		echo "klippy env not found at ${KLIPPER_ENV}, skipping pip install"
	fi
}

# Moonraker: Kalico docs set 'channel: dev' in [update_manager klipper].
set_moonraker_block() {
	[[ -f "${MOONRAKER_CONF}" ]] || { echo "no ${MOONRAKER_CONF}, add manually: [update_manager klipper] channel: dev"; return 0; }
	clear_moonraker_block
	if grep -q '^\[update_manager klipper\]' "${MOONRAKER_CONF}"; then
		echo "[update_manager klipper] already exists in ${MOONRAKER_CONF}; set 'channel: dev' there yourself"
		return 0
	fi
	printf '\n%s\n[update_manager klipper]\nchannel: dev\n%s\n' "${MARK_BEGIN}" "${MARK_END}" >>"${MOONRAKER_CONF}"
}

clear_moonraker_block() {
	[[ -f "${MOONRAKER_CONF}" ]] || return 0
	sed -i "\|^${MARK_BEGIN}\$|,\|^${MARK_END}\$|d" "${MOONRAKER_CONF}"
}

restart_services() {
	if [[ "${RESTART}" == "1" ]] && command -v systemctl &>/dev/null; then
		say "Restarting klipper and moonraker"
		sudo systemctl restart klipper || true
		sudo systemctl restart moonraker || true
	else
		echo "Services not restarted (restart klipper and moonraker yourself)."
	fi
}

firmware_note() {
	cat <<'EOF'

NOTE: the MCU firmware must match the host software. After switching, run
'FIRMWARE_RESTART' in the console; if Klipper reports a version mismatch, flash the
boards again from the RatOS configurator (MCU flashing) or with klipper-mcu-update.sh.
Klippy extensions from other sources (Beacon, led_effect, ...) may need reinstalling.
EOF
}

case "${ACTION}" in
status)
	show_status
	;;
kalico)
	[[ "$(current_flavor)" == "kalico" ]] && { echo "Already on Kalico."; show_status; exit 0; }
	require_clean
	say "Fetching Kalico (${KALICO_REPO} ${KALICO_BRANCH})"
	if git_k remote get-url kalico &>/dev/null; then
		git_k remote set-url kalico "${KALICO_REPO}"
	else
		git_k remote add kalico "${KALICO_REPO}"
	fi
	git_k fetch kalico "${KALICO_BRANCH}"
	git_k rev-parse --verify -q "refs/remotes/kalico/${KALICO_BRANCH}" >/dev/null || die "kalico/${KALICO_BRANCH} not found after fetch"
	remove_colliding_links "kalico/${KALICO_BRANCH}"
	say "Switching to kalico/${KALICO_BRANCH}"
	git_k checkout -B "${KALICO_BRANCH}" --track "kalico/${KALICO_BRANCH}"
	install_requirements
	set_moonraker_block
	restart_services
	firmware_note
	show_status
	;;
klipper)
	[[ "$(current_flavor)" == "klipper" ]] && { echo "Already on mainline Klipper."; show_status; exit 0; }
	require_clean
	git_k rev-parse --verify -q refs/heads/master >/dev/null || die "local branch 'master' (mainline Klipper) does not exist"
	say "Switching back to mainline Klipper (master)"
	git_k checkout master
	restore_removed_links
	install_requirements
	clear_moonraker_block
	restart_services
	firmware_note
	show_status
	;;
*)
	echo "Usage: $0 status|kalico|klipper [--no-restart]" >&2
	exit 2
	;;
esac
