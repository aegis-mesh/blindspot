#!/bin/bash -p
# Blindspot for IT teams: checks every account on a Mac, run as root by an MDM (macOS).
# https://gird.ai/blindspot, docs/fleet.md
#
# It lists the Mac's accounts and checks the Mac's shared places by name. It checks each account as
# that account: a copy of gird-check.sh, made by root in a folder only root can change, runs with
# --account-run through sudo -n -u, with a clean environment, and sends back a fixed set of lines.
# Root checks every line and builds the account's row itself. The result is saved in
# /var/db/blindspot/last.json, readable by root only. Nothing is sent anywhere.
# blindspot-fleet.sh carries gird-check.sh inside it; gird-fleet.sh needs gird-check.sh next to it.
# Run it from a file, by a path that holds a slash, with /bin/bash -p as its first line says. The file
# and every folder above it must be root's alone (a folder root owns with the sticky bit, as
# /private/tmp, is accepted).
#
#   sudo /bin/bash -p ./blindspot-fleet.sh               what an MDM runs: with no options it is
#                                                        --all-users --exit-zero --summary-to-stdout
#                                                        --deadline=3000
#   sudo /bin/bash -p ./blindspot-fleet.sh --all-users   a report per account
#     --all-users --list     who would be checked, and why anyone is not
#     --all-users --json     the result as JSON (--summary-to-stdout: one line)
#     --exit-zero  --deadline=<seconds>
#   sudo /bin/bash -p ./blindspot-fleet.sh --inventory   the saved inventory value
#                                                        (--stale-days=<days>, --result-tags)
#   Jamf Pro's three first arguments (/, the computer's name, the user's name) are dropped.
#   Accounts are shown as a keyed hash of their names when /var/db/blindspot/hash-key holds a secret.

# shellcheck disable=SC2034  # the generated tables carry fields only gird-check.sh reads

# The start (docs/designs/fleet-mode.md, How a run starts), before anything else: bash started with -p;
# a fixed PATH; the file's own path, which must hold a slash; that file and every folder above it
# root's alone; a copy of it in a new folder only root can open, checked by SHA-256; then that copy,
# started again with an empty environment. Everything after the start runs from the copy.
# Until -p is proven, a function from the environment may stand in for any builtin but the special
# ones, which posix mode finds first: so only an assignment, case and special builtins run here, and
# printf only after unset -f. SHELLOPTS=privileged puts p in $- yet imports functions, so both count.
POSIXLY_CORRECT=1; FL_O=$-; set +xvkaeufCET -B; unset -f declare; FL_FN=$(declare -F)
case $FL_O in *x*) FL_O= ;; esac
case $FL_O in *p*) case $FL_FN in '') FL_O=ok ;; esac ;; esac
case $FL_O in
  ok) unset POSIXLY_CORRECT FL_O FL_FN ;;
  *) unset -f printf; printf '%s\n' "blindspot: start it as its first line says, with /bin/bash -p, and without -x: without -p, bash takes functions and settings from its environment before the file can check anything. It stopped before doing anything." >&2; exit 13 ;;
esac
PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
unset BASH_ENV ENV CDPATH GLOBIGNORE TMPDIR
IFS=$' \t\n'; umask 077; export LC_ALL=C
NL=$'\n'
FLEET_REAL=0
# Every read of a GIRD_CHECK_* test setting below also needs FLEET_REAL=0 and EUID not 0, and the
# copy starts with env -i, so as root no test setting is read or passed on.
if [ "$EUID" -eq 0 ] || [ "${GIRD_CHECK_FLEET_REAL_ROOT:-}" = 1 ]; then FLEET_REAL=1; fi
FL_PATH=/usr/bin:/bin:/usr/sbin:/sbin
FL_STATE=/var/db/blindspot; FL_OWNER=0; FL_TMPROOT=/private/tmp; FL_OLD="/Library/Application Support/Blindspot"
FL_OSNAME=$(/usr/bin/uname -s 2>/dev/null)
if [ "$EUID" -ne 0 ] && [ "$FLEET_REAL" -eq 0 ]; then
  FL_STATE=${GIRD_CHECK_FLEET_STATE:-$FL_STATE}; FL_OWNER=$EUID; FL_OLD=${GIRD_CHECK_FLEET_OLD:-$FL_OLD}
  FL_OSNAME=${GIRD_CHECK_FLEET_OS:-$FL_OSNAME}
fi
# >>> packed-sha: written into blindspot-fleet.sh by tools/gen.sh; empty here, where gird-check.sh sits next to this file.
FL_PACKED_SHA=''
# <<< packed-sha

# What differs by OS, one small function each (macOS here; Linux has no fleet mode yet).
fl_um() { /usr/bin/stat -f '%u %Lp' "$1" 2>/dev/null; }   # owner and mode
fl_ul() { /usr/bin/stat -f '%u %l' "$1" 2>/dev/null; }    # owner and number of links
fl_size() { /usr/bin/stat -f %z "$1" 2>/dev/null; }
fl_sha256() { /usr/bin/env -i /usr/bin/shasum -a 256 2>/dev/null < "$1" | /usr/bin/cut -c1-64; }
# >>> owned-walk: copied from gird-check.sh by tools/gen.sh. Edit it there, then run it.
# owned_only UID PATH [sticky]: 0 when PATH and every folder above it are owned by root or UID and
# writable by no one else: the full mode read with four digits (so 002 is not read as 2), and no ACL
# entry that lets anyone write, add or delete. A path whose ACL can't be read fails. PATH must be
# resolved. With sticky, a folder that root owns with mode 1777, as /private/tmp, passes:
# there no other account can rename, unlink or replace a file root owns. Only gird-fleet.sh's start
# asks for it, and it then runs a copy of the file in a folder of its own (docs/designs/fleet-mode.md).
# The two calls that differ by OS: owner and mode, and whether an ACL entry lets anyone write (macOS).
oo_mode() { /usr/bin/stat -f '%u %Mp%03Lp' "$1" 2>/dev/null; }
oo_acl_open() { # 0: an entry lets someone write; 1: none does; 2: the ACL could not be read
  _oo_a=$(/bin/ls -lde "$1" 2>/dev/null) || return 2
  printf '%s\n' "$_oo_a" | /usr/bin/awk 'NR > 1 && / allow / && /write|append|add_file|add_subdirectory|delete|chown/ { f = 1 } END { exit !f }'
}
owned_only() {
  _oo_p=$2
  while :; do
    _oo_m=$(oo_mode "$_oo_p")
    case "$_oo_m" in "0 "*|"$1 "*) ;; *) return 1 ;; esac
    case "${_oo_m#* }" in [0-7][0-7][0-7][0-7]) ;; *) return 1 ;; esac
    if [ "${3:-}" = sticky ] && [ "$_oo_m" = "0 1777" ] && [ -d "$_oo_p" ]; then :
    else case "${_oo_m#* }" in ??[2367]?|???[2367]) return 1 ;; esac; fi
    oo_acl_open "$_oo_p"; [ $? -eq 1 ] || return 1
    [ "$_oo_p" = / ] && return 0
    _oo_p=${_oo_p%/*}; [ -n "$_oo_p" ] || _oo_p=/
  done
}
# <<< owned-walk

# The saved result's folder: root's, mode 0700. One that is a link, not a folder, or not root's with
# mode 0700 is moved aside and made again, unless it holds a hash-key: moved aside, the next run would
# find no hash-key and show the names it is there to hide. That folder stays as it is, nothing is
# written to it, and every run that needs it is refused until an admin makes it root's with mode 0700.
fl_state_ok() { [ ! -L "$FL_STATE" ] && [ -d "$FL_STATE" ] && [ "$(fl_um "$FL_STATE")" = "$FL_OWNER 700" ]; }
fl_state_prep() {
  if ! fl_state_ok; then
    { [ -L "$FL_STATE/hash-key" ] || [ -e "$FL_STATE/hash-key" ]; } && return 1
    if [ -L "$FL_STATE" ] || [ -e "$FL_STATE" ]; then
      /bin/mv -f -- "$FL_STATE" "$FL_STATE.replaced-$(/bin/date -u +%Y%m%d%H%M%S)-$$" 2>/dev/null || return 1
    fi
    /bin/mkdir -m 700 -- "$FL_STATE" 2>/dev/null || return 1
    fl_state_ok || return 1
  fi
}
fl_write() { # name text: written to a new file, then renamed into place, root's only
  fl_state_prep || return 1
  _sf=$(/usr/bin/mktemp "$FL_STATE/.$1.XXXXXX") || return 1
  printf '%s\n' "$2" > "$_sf" && /bin/chmod 600 "$_sf" && /bin/mv -f -- "$_sf" "$FL_STATE/$1" || { /bin/rm -f -- "$_sf"; return 1; }
}
# A run refused before it checks anything says why in the saved-result folder, so the inventory reads
# failed with that reason, not an older result or none. A run that only reads (--inventory, --list,
# --help) records nothing.
fl_record_args() { FL_RECORD=1; case " $* " in *" --inventory "*|*" --list "*|*" --help "*|*" -h "*) FL_RECORD=0 ;; esac; }
fl_refuse() { # exit-code reason message: the reason is a fixed phrase, never a path
  printf 'blindspot: %s\n' "$3" >&2
  [ "$FL_RECORD" -eq 1 ] && fl_write refused "refused $(/bin/date -u +%Y-%m-%dT%H:%MZ): $2$NL$(/bin/date -u +%s)" 2>/dev/null
  exit "$1"
}
fl_first_bad() { # PATH: the first folder from / down, or PATH itself, that fails the ownership walk
  _fb=""; _fr=${1#/}
  while :; do
    _fb="$_fb/${_fr%%/*}"; [ "$_fr" = "${_fr#*/}" ] && _fr="" || _fr=${_fr#*/}
    owned_only "$FL_OWNER" "$_fb" sticky || { printf '%s' "$_fb"; return; }
    [ -n "$_fr" ] || break
  done
  printf '%s' "$1"
}

if [ -z "${BLINDSPOT_STAGE:-}" ]; then
  # Jamf Pro passes three arguments first: the mount point, /, the computer's name and the user's
  # name, which may be empty. An MDM's unused parameters arrive empty and are dropped. With no options
  # at all it runs as the MDM runs it. The copy gets the options as they stand after this.
  if [ $# -ge 3 ] && [ "$1" = / ]; then shift 3; fi
  _args=(); for arg in "$@"; do [ -n "$arg" ] && _args+=("$arg"); done
  if [ "${#_args[@]}" -eq 0 ]; then set -- --all-users --exit-zero --summary-to-stdout --deadline=3000; else set -- "${_args[@]}"; fi
  fl_record_args "$@"
  if [ "$FL_OSNAME" != Darwin ]; then
    FL_RECORD=0
    case "$FL_OSNAME" in
      Linux) fl_refuse 13 "" "checking every account is built for macOS only so far; Linux comes next" ;;
      *) fl_refuse 13 "" "checking every account is built for macOS only" ;;
    esac
  fi
  [ "$EUID" -ne 0 ] && [ "$FLEET_REAL" -eq 1 ] && fl_refuse 13 "not run as root" "it needs root: run it with sudo, or from your MDM"
  # bash names the file it reads in BASH_SOURCE. Empty, it read standard input or bash -c; with no
  # slash, bash may have found the name in the current folder or on PATH.
  FL_SELF=${BASH_SOURCE[0]:-}
  case "$FL_SELF" in
    */*) ;;
    *) fl_refuse 13 "not run from a file by its path" "run it from a file, by a path that holds a slash, such as /bin/bash -p ./blindspot-fleet.sh: before anything else it checks who can change that file, then copies it. Standard input, bash -c and a bare file name are refused" ;;
  esac
  _d=$(cd -P -- "${FL_SELF%/*}/" 2>/dev/null && /bin/pwd -P) || _d=""
  FL_SELF="${_d%/}/${FL_SELF##*/}"
  # What root runs, and copies for every account, must be root's alone: this file (and, for
  # gird-fleet.sh, gird-check.sh next to it) and every folder above them, owned by root (the tests'
  # stand-in owns them in a test run) and writable by nobody else.
  _bad=""; _chk=""
  if [ -z "$_d" ] || [ -L "$FL_SELF" ] || [ ! -f "$FL_SELF" ]; then _bad=$FL_SELF
  elif ! owned_only "$FL_OWNER" "$FL_SELF" sticky; then _bad=$(fl_first_bad "$FL_SELF"); fi
  if [ -z "$FL_PACKED_SHA" ] && [ "$FL_RECORD" -eq 1 ] && [ -z "$_bad" ]; then
    _chk="${_d%/}/gird-check.sh"
    [ ! -L "$_chk" ] && [ -f "$_chk" ] || fl_refuse 13 "gird-check.sh is not next to gird-fleet.sh" "gird-check.sh must sit next to gird-fleet.sh, as a file, not a link"
    owned_only "$FL_OWNER" "$_chk" sticky || _bad=$(fl_first_bad "$_chk")
  fi
  # tests only: a path whose mode a test run can't give the script or a folder it must reach
  [ "$FLEET_REAL" -eq 0 ] && [ "$EUID" -ne 0 ] && [ -n "${GIRD_CHECK_FLEET_CHECK_ALSO:-}" ] && { owned_only "$FL_OWNER" "$GIRD_CHECK_FLEET_CHECK_ALSO" || _bad=$GIRD_CHECK_FLEET_CHECK_ALSO; }
  [ -z "$_bad" ] || fl_refuse 13 "the file or a folder above it can be changed by an account other than root" "the file it runs from, and every folder above it, must be owned by root and writable by no one else ($_bad is not): install it in such a folder and run it from there"
  # The copy: root's alone in a folder only root can open, so the file bash goes on reading can't
  # be swapped, and compared with the file just checked.
  FL_STAGE=$(/usr/bin/mktemp -d "$FL_TMPROOT/blindspot-run.XXXXXXXX" 2>/dev/null) || fl_refuse 13 "could not copy itself" "could not make a folder for its copy in $FL_TMPROOT"
  _ok=1
  [ ! -L "$FL_STAGE" ] && [ "$(fl_um "$FL_STAGE")" = "$FL_OWNER 700" ] || _ok=0
  for _p in "$FL_SELF:blindspot-fleet.sh" "$_chk:gird-check.sh"; do
    _src=${_p%:*}; [ -n "$_src" ] && [ "$_ok" -eq 1 ] || continue
    _h=$(fl_sha256 "$_src")
    /bin/cp -- "$_src" "$FL_STAGE/${_p##*:}" 2>/dev/null && /bin/chmod 600 "$FL_STAGE/${_p##*:}" && [ -n "$_h" ] || _ok=0
    # tests only: a copy that no longer matches the file
    [ "$FLEET_REAL" -eq 0 ] && [ "$EUID" -ne 0 ] && [ -n "${GIRD_CHECK_FLEET_STAGE_EDIT:-}" ] && printf '#\n' >> "$FL_STAGE/${_p##*:}"
    [ "$_ok" -eq 1 ] && [ "$(fl_sha256 "$FL_STAGE/${_p##*:}")" = "$_h" ] || _ok=0
  done
  [ "$_ok" -eq 1 ] || { /bin/rm -rf -- "$FL_STAGE"; fl_refuse 13 "its copy did not match the file" "its copy in $FL_STAGE did not match the file it was made from"; }
  set -- "PATH=$FL_PATH" "BLINDSPOT_STAGE=$FL_STAGE" /bin/bash -p "$FL_STAGE/blindspot-fleet.sh" "$@"
  if [ "$EUID" -ne 0 ] && [ "$FLEET_REAL" -eq 0 ]; then
    for _v in $(compgen -e); do case "$_v" in GIRD_CHECK_*|FLL_*) set -- "$_v=${!_v}" "$@" ;; esac; done   # tests only
  fi
  exec /usr/bin/env -i "$@"
fi

# From here on this is the copy. It runs only from a folder the start made: its name, root's with mode
# 0700, the copy root's with mode 0600; never from a BLINDSPOT_STAGE an environment carried in.
fl_record_args "$@"
FL_STAGE=$BLINDSPOT_STAGE; unset BLINDSPOT_STAGE
FL_SELF=${BASH_SOURCE[0]:-}
case "$FL_STAGE" in "$FL_TMPROOT"/blindspot-run.????????) ;; *) FL_STAGE="" ;; esac
if [ -z "$FL_STAGE" ] || [ "$FL_SELF" != "$FL_STAGE/blindspot-fleet.sh" ] || [ -L "$FL_STAGE" ] || [ "$(fl_um "$FL_STAGE")" != "$FL_OWNER 700" ]; then
  fl_refuse 13 "its copy was not where its start put it" "its copy is not in a folder its start made: run the file itself, never with BLINDSPOT_STAGE set"
fi
# The folder is root's, named as the start names it, and bash is reading this file from it: from here
# a refusal removes it too.
trap '/bin/rm -rf -- "$FL_STAGE"' EXIT
if [ -L "$FL_SELF" ] || [ ! -f "$FL_SELF" ] || [ "$(fl_um "$FL_SELF")" != "$FL_OWNER 600" ] || ! owned_only "$FL_OWNER" "$FL_SELF" sticky; then
  fl_refuse 13 "its copy was not where its start put it" "its copy is not in a folder its start made: run the file itself, never with BLINDSPOT_STAGE set"
fi
FL_CHECK="$FL_STAGE/gird-check.sh"
cd / || exit 13

ALL=0; ALLUSERS=0; JSON=0; SUMOUT=0; EXITZERO=0; LISTONLY=0; HASHKEY=""; INVENTORY=0; RESULTTAGS=0
DEADLINE=""; STALE_DAYS=""
fleet_usage() { fl_refuse "${2:-2}" "${3:-it was started with options it does not take together}" "$1"; }
for arg in "$@"; do
  case "$arg" in
    --all-users) ALLUSERS=1 ;;
    --json) JSON=1 ;;
    --summary-to-stdout) SUMOUT=1 ;;
    --exit-zero) EXITZERO=1 ;;
    --list) LISTONLY=1 ;;
    --hash-accounts|--hash-accounts=*) fleet_usage "--hash-accounts is not taken as an argument: every account can read root's arguments while it runs, and the MDM keeps them in its logs. Put the secret in $FL_STATE/hash-key instead (docs/fleet-reference.md, Account names as a keyed hash)" 2 "--hash-accounts was given as an argument" ;;
    --deadline=*) DEADLINE=${arg#*=} ;;
    --inventory) INVENTORY=1 ;;
    --stale-days=*) STALE_DAYS=${arg#*=} ;;
    --result-tags) RESULTTAGS=1 ;;
    --all) ALL=1 ;;
    -h|--help) /usr/bin/sed -n '2,/^$/p' "$FL_SELF" | /usr/bin/sed -n 's/^# \{0,1\}//p'; exit 0 ;;
    *) fleet_usage "it does not take ${arg%%=*} (try --help)" 2 "it was given a word it does not take" ;;
  esac
done
case "$DEADLINE" in ''|[1-9]|[1-9][0-9]|[1-9][0-9][0-9]|[1-9][0-9][0-9][0-9]|[1-9][0-9][0-9][0-9][0-9]) ;; *) fleet_usage "--deadline takes a number of seconds, up to 99999" ;; esac
case "$STALE_DAYS" in ''|[1-9]|[12][0-9]|30) ;; *) fleet_usage "--stale-days takes a number of days, from 1 to 30" ;; esac
if [ "$ALLUSERS" -eq 0 ]; then
  for _o in "$JSON:--json" "$SUMOUT:--summary-to-stdout" "$EXITZERO:--exit-zero" "$LISTONLY:--list" "${DEADLINE:+1}:--deadline"; do
    [ "${_o%%:*}" = 1 ] && fleet_usage "${_o#*:} works with --all-users only"
  done
fi
[ -n "$STALE_DAYS" ] && [ "$INVENTORY" -eq 0 ] && fleet_usage "--stale-days works with --inventory only"
[ "$RESULTTAGS" -eq 1 ] && [ "$INVENTORY" -eq 0 ] && fleet_usage "--result-tags works with --inventory only"
[ "$ALLUSERS" -eq 1 ] && [ "$INVENTORY" -eq 1 ] && fleet_usage "--inventory reads the saved result: run it without --all-users"
[ "$ALLUSERS" -eq 1 ] || [ "$INVENTORY" -eq 1 ] || fleet_usage "give --all-users to check every account, or --inventory to read the saved result (try --help)"
[ "$JSON" -eq 1 ] && [ "$SUMOUT" -eq 1 ] && fleet_usage "choose --json or --summary-to-stdout, not both"
[ "$ALL" -eq 1 ] && fleet_usage "--all is refused with --all-users: Desktop and Documents can hold cloud files that download when read" 13 "--all was given"
if [ "$EUID" -ne 0 ] && { [ "$FLEET_REAL" -eq 1 ] || [ "${GIRD_CHECK_FLEET_ROOT:-}" != 1 ]; }; then
  fleet_usage "$( [ "$INVENTORY" -eq 1 ] && printf '%s' '--inventory' || printf '%s' '--all-users') needs root: run it with sudo, or from your MDM" 13 "not run as root"
fi
# --hash-accounts: the secret lives only in a file root placed, root's alone, never in an argument.
if [ "$ALLUSERS" -eq 1 ] && { [ -L "$FL_STATE/hash-key" ] || [ -e "$FL_STATE/hash-key" ]; }; then
  _hk="$FL_STATE/hash-key"; _hd=$(cd -P -- "$FL_STATE" 2>/dev/null && /bin/pwd -P)
  if fl_state_ok && [ -n "$_hd" ] && [ ! -L "$_hk" ] && [ -f "$_hk" ] && [ "$(fl_um "$_hk")" = "$FL_OWNER 600" ] && owned_only "$FL_OWNER" "$_hd/hash-key" &&
     [ "$(fl_size "$_hk")" -le 200 ]; then
    HASHKEY=$(/bin/cat -- "$_hk"; printf x); HASHKEY=${HASHKEY%x}; HASHKEY=${HASHKEY%"$NL"}
  fi
  case "$HASHKEY" in ''|*[!A-Za-z0-9._~+/=-]*) fl_refuse 13 "the hash-key file is not root's alone, or not one line of letters and digits" "$_hk must be root's, mode 0600, in a folder that is root's with mode 0700, and hold one line of letters, digits and . _ ~ + / = - only" ;; esac
fi
HOME=/var/empty

TTY=0; [ -t 1 ] && TTY=1
# The places the tables below name, for an account that is not there: root reads none of them.
H=/var/empty; AS="$H/Library/Application Support"; WIN=0; _os=mac; _pd=""; WLAPP=""
APP_CLAUDE=/Applications/Claude.app; APP_CURSOR=/Applications/Cursor.app
APP_WINDSURF=/Applications/Windsurf.app; APP_ANTIGRAVITY=/Applications/Antigravity.app; APP_DEVIN=/Applications/Devin.app
GOOSE_CFG="$H/.config/goose"; GOOSE_DATA="$H/.local/share/goose"
unset CLAUDE_CONFIG_DIR CODEX_HOME
: "$WIN" "$_os" "$_pd" "$WLAPP" "$GOOSE_CFG" "$GOOSE_DATA"

# ---------------------------------------------------------------------------
# The tables gird-check.sh checks with, written here by tools/gen.sh: never edit them here.
# ---------------------------------------------------------------------------
# >>> keys: generated from data/keys.tsv by tools/gen.sh. Edit that file, then run it.
ALL_KEYS='sk-ant-[A-Za-z0-9_-]{90,}|sk-or-v1-[a-f0-9]{64}|sk-proj-[A-Za-z0-9_-]{120,}|sk-proj-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}([^A-Za-z0-9_-]|$)|sk-None-[A-Za-z0-9_-]{120,}|sk-None-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}([^A-Za-z0-9_-]|$)|sk-svcacct-[A-Za-z0-9_-]{60,}|sk-svcacct-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}([^A-Za-z0-9_-]|$)|sk-admin-[A-Za-z0-9_-]{120,}|(^|[^A-Za-z0-9-])sk-[A-Za-z0-9]{48}([^A-Za-z0-9]|$)|(^|[^A-Za-z0-9+/_-])AIza[0-9A-Za-z_-]{35}|(^|[^A-Za-z0-9])AQ\.[A-Za-z0-9_-]{40,}|gsk_[A-Za-z0-9]{52}|xai-[A-Za-z0-9]{64,}|(^|[^A-Za-z0-9_])hf_[A-Za-z0-9]{34,40}([^A-Za-z0-9_]|$)|pplx-[A-Za-z0-9]{40,52}|(^|[^A-Za-z0-9+/_-])r8_[A-Za-z0-9]{37}|(^|[^A-Za-z0-9])(AKIA|ASIA)[A-Z0-9]{16}([^A-Z0-9]|$)|ABSKQmVkcm9ja0FQSUtleS[A-Za-z0-9+/]{60,}|bedrock-api-key-YmVkcm9jay5hbWF6b25hd3MuY29t[A-Za-z0-9+/=]{144}|gh[pour]_[A-Za-z0-9]{36}|(^|[^A-Za-z0-9_])ghs_[A-Za-z0-9]{36}([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ghs_[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}|github_pat_[A-Za-z0-9]{22}_[A-Za-z0-9]{59}|npm_[A-Za-z0-9]{36}|(^|[^A-Za-z0-9_-])dapi[a-f0-9]{32}(-[0-9])?([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])gl(pat|dt|rt|ft|soat)-[A-Za-z0-9_-]{20}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])xox[bp]-[0-9]{8,14}-[0-9]{8,14}(-[0-9]{8,14})?-[A-Za-z0-9]{24,34}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_.-])(xoxe\.)?xapp-[0-9]-[A-Za-z0-9]{8,14}-[0-9]{8,16}-[A-Za-z0-9]{32,}|hooks[.]slack[.]com/services/T[A-Z0-9]{8,12}/B[A-Z0-9]{8,12}/[A-Za-z0-9]{24}([^A-Za-z0-9]|$)|(^|[^A-Za-z0-9_])[sr]k_live_[A-Za-z0-9]{20,247}([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])whsec_[A-Za-z0-9]{32,}([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_.-])SG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}([^A-Za-z0-9_.-]|$)|(^|[^A-Za-z0-9_-])pypi-AgEIcHlwaS5vcmc[A-Za-z0-9_-]{70,}|(^|[^A-Za-z0-9_-])dckr_pat_[A-Za-z0-9_-]{27}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])do[opr]_v1_[a-f0-9]{64}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_.-])hvs\.[A-Za-z0-9_-]{90,120}([^A-Za-z0-9_.-]|$)|(^|[^A-Za-z0-9_-])nvapi-[A-Za-z0-9_-]{64}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])lsv2_(pt|sk)_[a-f0-9]{32}_[a-f0-9]{10}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])shp(at|pa)_[a-fA-F0-9]{32}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])sntryu_[a-f0-9]{64}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])sntrys_[A-Za-z0-9+/=]{100,255}_[A-Za-z0-9+/]{43}([^A-Za-z0-9+/_=-]|$)|(^|[^A-Za-z0-9_-])sb_secret_[A-Za-z0-9_-]{22}_[A-Za-z0-9_-]{8}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])ops_eyJ[A-Za-z0-9+/]{250,}={0,3}|(^|[^A-Za-z0-9_~.+/-])[A-Za-z0-9_~.-]{3}[78]Q~[A-Za-z0-9_~.-]{31,34}([^A-Za-z0-9_~.+/-]|$)|(^|[^A-Za-z0-9])[A-Za-z0-9]{52}JQQJ99[A-Za-z0-9][A-L][A-Za-z0-9]{12}AAAAAZDO[A-Za-z0-9]{4}([A-Za-z0-9]{2}==)?([^A-Za-z0-9+/_=-]|$)|(^|[^A-Za-z0-9])[A-Za-z0-9]{52}JQQJ99[A-Za-z0-9][A-L][A-Za-z0-9]{12}AAA[A-Zabd-o]ACOG[A-Za-z0-9]{4}([A-Za-z0-9]{2}==)?([^A-Za-z0-9+/_=-]|$)|(^|[^A-Za-z0-9+/_-])[A-Za-z0-9+/]{76}\+ASt[A-Za-z0-9+/]{5}[AQgw]==([^A-Za-z0-9+/_=-]|$)|(^|[^A-Za-z0-9])AccountName=[a-z0-9]{3,24};AccountKey=[A-Za-z0-9+/]{86}=='
KEY_PASSES='sk-ant-[A-Za-z0-9_-]{90,}|sk-or-v1-[a-f0-9]{64}|sk-proj-[A-Za-z0-9_-]{120,}|sk-proj-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}([^A-Za-z0-9_-]|$)|sk-None-[A-Za-z0-9_-]{120,}|sk-None-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}([^A-Za-z0-9_-]|$)|sk-svcacct-[A-Za-z0-9_-]{60,}|sk-svcacct-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}([^A-Za-z0-9_-]|$)|sk-admin-[A-Za-z0-9_-]{120,}|(^|[^A-Za-z0-9-])sk-[A-Za-z0-9]{48}([^A-Za-z0-9]|$)|(^|[^A-Za-z0-9+/_-])AIza[0-9A-Za-z_-]{35}|(^|[^A-Za-z0-9])AQ\.[A-Za-z0-9_-]{40,}|gsk_[A-Za-z0-9]{52}|xai-[A-Za-z0-9]{64,}|(^|[^A-Za-z0-9_])hf_[A-Za-z0-9]{34,40}([^A-Za-z0-9_]|$)|pplx-[A-Za-z0-9]{40,52}|(^|[^A-Za-z0-9+/_-])r8_[A-Za-z0-9]{37}|(^|[^A-Za-z0-9])(AKIA|ASIA)[A-Z0-9]{16}([^A-Z0-9]|$)|ABSKQmVkcm9ja0FQSUtleS[A-Za-z0-9+/]{60,}|bedrock-api-key-YmVkcm9jay5hbWF6b25hd3MuY29t[A-Za-z0-9+/=]{144}|gh[pour]_[A-Za-z0-9]{36}|(^|[^A-Za-z0-9_])ghs_[A-Za-z0-9]{36}([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ghs_[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}|github_pat_[A-Za-z0-9]{22}_[A-Za-z0-9]{59}|npm_[A-Za-z0-9]{36}
(^|[^A-Za-z0-9_-])dapi[a-f0-9]{32}(-[0-9])?([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])gl(pat|dt|rt|ft|soat)-[A-Za-z0-9_-]{20}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])xox[bp]-[0-9]{8,14}-[0-9]{8,14}(-[0-9]{8,14})?-[A-Za-z0-9]{24,34}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_.-])(xoxe\.)?xapp-[0-9]-[A-Za-z0-9]{8,14}-[0-9]{8,16}-[A-Za-z0-9]{32,}|hooks[.]slack[.]com/services/T[A-Z0-9]{8,12}/B[A-Z0-9]{8,12}/[A-Za-z0-9]{24}([^A-Za-z0-9]|$)|(^|[^A-Za-z0-9_])[sr]k_live_[A-Za-z0-9]{20,247}([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])whsec_[A-Za-z0-9]{32,}([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_.-])SG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}([^A-Za-z0-9_.-]|$)|(^|[^A-Za-z0-9_-])pypi-AgEIcHlwaS5vcmc[A-Za-z0-9_-]{70,}|(^|[^A-Za-z0-9_-])dckr_pat_[A-Za-z0-9_-]{27}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])do[opr]_v1_[a-f0-9]{64}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_.-])hvs\.[A-Za-z0-9_-]{90,120}([^A-Za-z0-9_.-]|$)|(^|[^A-Za-z0-9_-])nvapi-[A-Za-z0-9_-]{64}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])lsv2_(pt|sk)_[a-f0-9]{32}_[a-f0-9]{10}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])shp(at|pa)_[a-fA-F0-9]{32}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])sntryu_[a-f0-9]{64}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])sntrys_[A-Za-z0-9+/=]{100,255}_[A-Za-z0-9+/]{43}([^A-Za-z0-9+/_=-]|$)|(^|[^A-Za-z0-9_-])sb_secret_[A-Za-z0-9_-]{22}_[A-Za-z0-9_-]{8}([^A-Za-z0-9_-]|$)|(^|[^A-Za-z0-9_-])ops_eyJ[A-Za-z0-9+/]{250,}={0,3}|(^|[^A-Za-z0-9_~.+/-])[A-Za-z0-9_~.-]{3}[78]Q~[A-Za-z0-9_~.-]{31,34}([^A-Za-z0-9_~.+/-]|$)|(^|[^A-Za-z0-9])[A-Za-z0-9]{52}JQQJ99[A-Za-z0-9][A-L][A-Za-z0-9]{12}AAAAAZDO[A-Za-z0-9]{4}([A-Za-z0-9]{2}==)?([^A-Za-z0-9+/_=-]|$)|(^|[^A-Za-z0-9])[A-Za-z0-9]{52}JQQJ99[A-Za-z0-9][A-L][A-Za-z0-9]{12}AAA[A-Zabd-o]ACOG[A-Za-z0-9]{4}([A-Za-z0-9]{2}==)?([^A-Za-z0-9+/_=-]|$)|(^|[^A-Za-z0-9+/_-])[A-Za-z0-9+/]{76}\+ASt[A-Za-z0-9+/]{5}[AQgw]==([^A-Za-z0-9+/_=-]|$)|(^|[^A-Za-z0-9])AccountName=[a-z0-9]{3,24};AccountKey=[A-Za-z0-9+/]{86}=='
KEY_ALTS='sk-ant-[A-Za-z0-9_-]{90,}
sk-or-v1-[a-f0-9]{64}
sk-proj-[A-Za-z0-9_-]{120,}
sk-proj-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}([^A-Za-z0-9_-]|$)
sk-None-[A-Za-z0-9_-]{120,}
sk-None-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}([^A-Za-z0-9_-]|$)
sk-svcacct-[A-Za-z0-9_-]{60,}
sk-svcacct-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}([^A-Za-z0-9_-]|$)
sk-admin-[A-Za-z0-9_-]{120,}
(^|[^A-Za-z0-9-])sk-[A-Za-z0-9]{48}([^A-Za-z0-9]|$)
(^|[^A-Za-z0-9+/_-])AIza[0-9A-Za-z_-]{35}
(^|[^A-Za-z0-9])AQ\.[A-Za-z0-9_-]{40,}
gsk_[A-Za-z0-9]{52}
xai-[A-Za-z0-9]{64,}
(^|[^A-Za-z0-9_])hf_[A-Za-z0-9]{34,40}([^A-Za-z0-9_]|$)
pplx-[A-Za-z0-9]{40,52}
(^|[^A-Za-z0-9+/_-])r8_[A-Za-z0-9]{37}
(^|[^A-Za-z0-9])(AKIA|ASIA)[A-Z0-9]{16}([^A-Z0-9]|$)
ABSKQmVkcm9ja0FQSUtleS[A-Za-z0-9+/]{60,}
bedrock-api-key-YmVkcm9jay5hbWF6b25hd3MuY29t[A-Za-z0-9+/=]{144}
gh[pour]_[A-Za-z0-9]{36}
(^|[^A-Za-z0-9_])ghs_[A-Za-z0-9]{36}([^A-Za-z0-9_]|$)
(^|[^A-Za-z0-9_])ghs_[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}
github_pat_[A-Za-z0-9]{22}_[A-Za-z0-9]{59}
npm_[A-Za-z0-9]{36}

(^|[^A-Za-z0-9_-])dapi[a-f0-9]{32}(-[0-9])?([^A-Za-z0-9_-]|$)
(^|[^A-Za-z0-9_-])gl(pat|dt|rt|ft|soat)-[A-Za-z0-9_-]{20}([^A-Za-z0-9_-]|$)
(^|[^A-Za-z0-9_-])xox[bp]-[0-9]{8,14}-[0-9]{8,14}(-[0-9]{8,14})?-[A-Za-z0-9]{24,34}([^A-Za-z0-9_-]|$)
(^|[^A-Za-z0-9_.-])(xoxe\.)?xapp-[0-9]-[A-Za-z0-9]{8,14}-[0-9]{8,16}-[A-Za-z0-9]{32,}
hooks[.]slack[.]com/services/T[A-Z0-9]{8,12}/B[A-Z0-9]{8,12}/[A-Za-z0-9]{24}([^A-Za-z0-9]|$)
(^|[^A-Za-z0-9_])[sr]k_live_[A-Za-z0-9]{20,247}([^A-Za-z0-9_]|$)
(^|[^A-Za-z0-9_])whsec_[A-Za-z0-9]{32,}([^A-Za-z0-9_]|$)
(^|[^A-Za-z0-9_.-])SG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}([^A-Za-z0-9_.-]|$)
(^|[^A-Za-z0-9_-])pypi-AgEIcHlwaS5vcmc[A-Za-z0-9_-]{70,}
(^|[^A-Za-z0-9_-])dckr_pat_[A-Za-z0-9_-]{27}([^A-Za-z0-9_-]|$)
(^|[^A-Za-z0-9_-])do[opr]_v1_[a-f0-9]{64}([^A-Za-z0-9_-]|$)
(^|[^A-Za-z0-9_.-])hvs\.[A-Za-z0-9_-]{90,120}([^A-Za-z0-9_.-]|$)
(^|[^A-Za-z0-9_-])nvapi-[A-Za-z0-9_-]{64}([^A-Za-z0-9_-]|$)
(^|[^A-Za-z0-9_-])lsv2_(pt|sk)_[a-f0-9]{32}_[a-f0-9]{10}([^A-Za-z0-9_-]|$)
(^|[^A-Za-z0-9_-])shp(at|pa)_[a-fA-F0-9]{32}([^A-Za-z0-9_-]|$)
(^|[^A-Za-z0-9_-])sntryu_[a-f0-9]{64}([^A-Za-z0-9_-]|$)
(^|[^A-Za-z0-9_-])sntrys_[A-Za-z0-9+/=]{100,255}_[A-Za-z0-9+/]{43}([^A-Za-z0-9+/_=-]|$)
(^|[^A-Za-z0-9_-])sb_secret_[A-Za-z0-9_-]{22}_[A-Za-z0-9_-]{8}([^A-Za-z0-9_-]|$)
(^|[^A-Za-z0-9_-])ops_eyJ[A-Za-z0-9+/]{250,}={0,3}
(^|[^A-Za-z0-9_~.+/-])[A-Za-z0-9_~.-]{3}[78]Q~[A-Za-z0-9_~.-]{31,34}([^A-Za-z0-9_~.+/-]|$)
(^|[^A-Za-z0-9])[A-Za-z0-9]{52}JQQJ99[A-Za-z0-9][A-L][A-Za-z0-9]{12}AAAAAZDO[A-Za-z0-9]{4}([A-Za-z0-9]{2}==)?([^A-Za-z0-9+/_=-]|$)
(^|[^A-Za-z0-9])[A-Za-z0-9]{52}JQQJ99[A-Za-z0-9][A-L][A-Za-z0-9]{12}AAA[A-Zabd-o]ACOG[A-Za-z0-9]{4}([A-Za-z0-9]{2}==)?([^A-Za-z0-9+/_=-]|$)
(^|[^A-Za-z0-9+/_-])[A-Za-z0-9+/]{76}\+ASt[A-Za-z0-9+/]{5}[AQgw]==([^A-Za-z0-9+/_=-]|$)
(^|[^A-Za-z0-9])AccountName=[a-z0-9]{3,24};AccountKey=[A-Za-z0-9+/]{86}=='
PROVIDER_IDS="anthropic openrouter openai google groq xai huggingface perplexity replicate aws github npm databricks gitlab slack stripe sendgrid pypi dockerhub digitalocean vault nvidia langsmith shopify sentry supabase onepassword azureentra azuredevops azureai azurestorage"
KEY_STARTS='sk-ant-|sk-or-v1-|sk-|AIza|AQ[.]|gsk_|xai-|hf_(?:(?<![A-Za-z0-9_]hf_)|(?<=\\[ntr]hf_))|pplx-|r8_(?:(?<![A-Za-z0-9+/_-]r8_)|(?<=\\[ntr]r8_))|AKIA|ASIA|ABSK|bedrock-api-key|gh[pousr]_|github_pat_|npm_|dapi(?:(?<![A-Za-z0-9_-]dapi)|(?<=\\[ntr]dapi))|glpat-|gldt-|glrt-|glft-|glsoat-|xoxb-|xoxp-|xoxe[.]xapp-|xapp-|hooks[.]slack[.]com|sk_live_|rk_live_|whsec_|SG[.](?:(?<![A-Za-z0-9_.-]SG[.])|(?<=\\[ntr]SG[.]))|pypi-AgEIcHlwaS5vcmc(?:(?<![A-Za-z0-9_-]pypi-AgEIcHlwaS5vcmc)|(?<=\\[ntr]pypi-AgEIcHlwaS5vcmc))|dckr_pat_(?:(?<![A-Za-z0-9_-]dckr_pat_)|(?<=\\[ntr]dckr_pat_))|dop_v1_|doo_v1_|dor_v1_|hvs[.](?:(?<![A-Za-z0-9_.-]hvs[.])|(?<=\\[ntr]hvs[.]))|nvapi-(?:(?<![A-Za-z0-9_-]nvapi-)|(?<=\\[ntr]nvapi-))|lsv2_pt_|lsv2_sk_|shpat_|shppa_|sntryu_|sntrys_|sb_secret_(?:(?<![A-Za-z0-9_-]sb_secret_)|(?<=\\[ntr]sb_secret_))|ops_eyJ(?:(?<![A-Za-z0-9_-]ops_eyJ)|(?<=\\[ntr]ops_eyJ))|7Q~|8Q~|JQQJ99|[+]ASt|AccountName='
PASS_FIXED='sk-ant-
sk-or-v1-
sk-
AIza
AQ.
gsk_
xai-
hf_
pplx-
r8_
AKIA
ASIA
ABSK
bedrock-api-key
ghp_
gho_
ghu_
ghs_
ghr_
github_pat_
npm_

dapi
glpat-
gldt-
glrt-
glft-
glsoat-
xoxb-
xoxp-
xoxe.xapp-
xapp-
hooks.slack.com
sk_live_
rk_live_
whsec_
SG.
pypi-AgEIcHlwaS5vcmc
dckr_pat_
dop_v1_
doo_v1_
dor_v1_
hvs.
nvapi-
lsv2_pt_
lsv2_sk_
shpat_
shppa_
sntryu_
sntrys_
sb_secret_
ops_eyJ
7Q~
8Q~
JQQJ99
+ASt
AccountName='
PROV_AWK='
function at(s, t, o,   b) { for (b = 0; b <= 2; b++) if (substr(s, b + o + 1, length(t)) == t) return 1; return 0 }
function prov(s) {
  if (at(s, "7Q~", 3) || at(s, "8Q~", 3)) return "Microsoft Entra"
  if ((at(s, "JQQJ99", 52) && at(s, "AAAAAZDO", 72))) return "Azure DevOps"
  if ((at(s, "JQQJ99", 52) && at(s, "ACOG", 76))) return "Azure AI"
  if ((at(s, "+ASt", 76) && at(s, "==", 86)) || at(s, "AccountName=", 0)) return "Azure Storage"
  sub(/^[^A-Za-z]*\\[ntr"]/, "", s); sub(/^[^A-Za-z]+/, "", s)
  if (s ~ /^(sk-ant-)/) return "Anthropic"
  if (s ~ /^(sk-or-v1-)/) return "OpenRouter"
  if (s ~ /^(sk-)/) return "OpenAI"
  if (s ~ /^(AIza|AQ[.])/) return "Google"
  if (s ~ /^(gsk_)/) return "Groq"
  if (s ~ /^(xai-)/) return "xAI"
  if (s ~ /^(hf_)/) return "Hugging Face"
  if (s ~ /^(pplx-)/) return "Perplexity"
  if (s ~ /^(r8_)/) return "Replicate"
  if (s ~ /^(AKIA|ASIA|ABSK|bedrock-api-key)/) return "AWS"
  if (s ~ /^(gh[pousr]_|github_pat_)/) return "GitHub"
  if (s ~ /^(npm_)/) return "npm"
  if (s ~ /^(dapi)/) return "Databricks"
  if (s ~ /^(glpat-|gldt-|glrt-|glft-|glsoat-)/) return "GitLab"
  if (s ~ /^(xoxb-|xoxp-|xoxe[.]xapp-|xapp-|hooks[.]slack[.]com)/) return "Slack"
  if (s ~ /^(sk_live_|rk_live_|whsec_)/) return "Stripe"
  if (s ~ /^(SG[.])/) return "SendGrid"
  if (s ~ /^(pypi-AgEIcHlwaS5vcmc)/) return "PyPI"
  if (s ~ /^(dckr_pat_)/) return "Docker Hub"
  if (s ~ /^(dop_v1_|doo_v1_|dor_v1_)/) return "DigitalOcean"
  if (s ~ /^(hvs[.])/) return "HashiCorp Vault"
  if (s ~ /^(nvapi-)/) return "NVIDIA"
  if (s ~ /^(lsv2_pt_|lsv2_sk_)/) return "LangSmith"
  if (s ~ /^(shpat_|shppa_)/) return "Shopify"
  if (s ~ /^(sntryu_|sntrys_)/) return "Sentry"
  if (s ~ /^(sb_secret_)/) return "Supabase"
  if (s ~ /^(ops_eyJ)/) return "1Password"
  return ""
}
function pmax(p) { if (p == "GitHub") return 1024; if (p == "PyPI") return 600; if (p == "Sentry") return 320; if (p == "1Password") return 1024; return 300 }'
prov_id() { case "$1" in "Anthropic") printf anthropic ;; "OpenRouter") printf openrouter ;; "OpenAI") printf openai ;; "Google") printf google ;; "Groq") printf groq ;; "xAI") printf xai ;; "Hugging Face") printf huggingface ;; "Perplexity") printf perplexity ;; "Replicate") printf replicate ;; "AWS") printf aws ;; "GitHub") printf github ;; "npm") printf npm ;; "Databricks") printf databricks ;; "GitLab") printf gitlab ;; "Slack") printf slack ;; "Stripe") printf stripe ;; "SendGrid") printf sendgrid ;; "PyPI") printf pypi ;; "Docker Hub") printf dockerhub ;; "DigitalOcean") printf digitalocean ;; "HashiCorp Vault") printf vault ;; "NVIDIA") printf nvidia ;; "LangSmith") printf langsmith ;; "Shopify") printf shopify ;; "Sentry") printf sentry ;; "Supabase") printf supabase ;; "1Password") printf onepassword ;; "Microsoft Entra") printf azureentra ;; "Azure DevOps") printf azuredevops ;; "Azure AI") printf azureai ;; "Azure Storage") printf azurestorage ;; esac; }
# <<< keys
# >>> auto-approve: generated from data/auto-approve.tsv by tools/gen.sh. Edit that file, then run it.
AA_TABLE="Claude Code|all|${CLAUDE_CONFIG_DIR:-$H/.claude}/settings.json|bypassPermissions|\"permissions\": {\"defaultMode\": \"bypassPermissions\"
Claude Code|all|${CLAUDE_CONFIG_DIR:-$H/.claude}/settings.json|permissions.allow: Bash|\"permissions\": {\"allow\": [\"Bash\"
Claude Code|all|${CLAUDE_CONFIG_DIR:-$H/.claude}/settings.json|permissions.allow: Bash(*)|\"permissions\": {\"allow\": [\"Bash(*)\"
Codex|all|${CODEX_HOME:-$H/.codex}/config.toml|never asks, full access|approval_policy = \"never\"|sandbox_mode = \"danger-full-access\"|!default_permissions
Codex|all|${CODEX_HOME:-$H/.codex}/config.toml|never asks, full access profile|approval_policy = \"never\"|default_permissions = \":danger-full-access\"
Codex|all|{PROJECT}/.codex/config.toml|never asks, full access, when the project is trusted|approval_policy = \"never\"|sandbox_mode = \"danger-full-access\"|!default_permissions
Codex|all|{PROJECT}/.codex/config.toml|never asks, full access profile, when the project is trusted|approval_policy = \"never\"|default_permissions = \":danger-full-access\"
Codex|all|${CODEX_HOME:-$H/.codex}/config.toml|full access, default approvals|sandbox_mode = \"danger-full-access\"|!approval_policy|!default_permissions
Codex|all|${CODEX_HOME:-$H/.codex}/config.toml|full access, on-request approvals|approval_policy = \"on-request\"|sandbox_mode = \"danger-full-access\"|!default_permissions
Codex|all|${CODEX_HOME:-$H/.codex}/config.toml|full access, on-failure approvals|approval_policy = \"on-failure\"|sandbox_mode = \"danger-full-access\"|!default_permissions
Codex|all|${CODEX_HOME:-$H/.codex}/config.toml|full access, granular approvals|approval_policy = { granular = {|sandbox_mode = \"danger-full-access\"|!default_permissions
Codex|all|${CODEX_HOME:-$H/.codex}/config.toml|full access profile, default approvals|default_permissions = \":danger-full-access\"|!approval_policy
Codex|all|${CODEX_HOME:-$H/.codex}/config.toml|full access profile, on-request approvals|approval_policy = \"on-request\"|default_permissions = \":danger-full-access\"
Codex|all|${CODEX_HOME:-$H/.codex}/config.toml|full access profile, on-failure approvals|approval_policy = \"on-failure\"|default_permissions = \":danger-full-access\"
Codex|all|${CODEX_HOME:-$H/.codex}/config.toml|full access profile, granular approvals|approval_policy = { granular = {|default_permissions = \":danger-full-access\"
Codex|all|{PROJECT}/.codex/config.toml|full access, default approvals, when the project is trusted|sandbox_mode = \"danger-full-access\"|!approval_policy|!default_permissions
Codex|all|{PROJECT}/.codex/config.toml|full access, on-request approvals, when the project is trusted|approval_policy = \"on-request\"|sandbox_mode = \"danger-full-access\"|!default_permissions
Codex|all|{PROJECT}/.codex/config.toml|full access, on-failure approvals, when the project is trusted|approval_policy = \"on-failure\"|sandbox_mode = \"danger-full-access\"|!default_permissions
Codex|all|{PROJECT}/.codex/config.toml|full access, granular approvals, when the project is trusted|approval_policy = { granular = {|sandbox_mode = \"danger-full-access\"|!default_permissions
Codex|all|{PROJECT}/.codex/config.toml|full access profile, default approvals, when the project is trusted|default_permissions = \":danger-full-access\"|!approval_policy
Codex|all|{PROJECT}/.codex/config.toml|full access profile, on-request approvals, when the project is trusted|approval_policy = \"on-request\"|default_permissions = \":danger-full-access\"
Codex|all|{PROJECT}/.codex/config.toml|full access profile, on-failure approvals, when the project is trusted|approval_policy = \"on-failure\"|default_permissions = \":danger-full-access\"
Codex|all|{PROJECT}/.codex/config.toml|full access profile, granular approvals, when the project is trusted|approval_policy = { granular = {|default_permissions = \":danger-full-access\"
VS Code Copilot|all|$AS/Code/User/settings.json|chat.tools.global.autoApprove|\"chat.tools.global.autoApprove\": true
VS Code Copilot|all|$AS/Code/User/settings.json|chat.permissions.default: autoApprove|\"chat.permissions.default\": \"autoApprove\"
VS Code Copilot|all|$AS/Code/User/settings.json|chat.permissions.default: autopilot|\"chat.permissions.default\": \"autopilot\"
VS Code Copilot|all|$AS/Code/User/settings.json|chat.defaultConfiguration: allowAll|\"chat.defaultConfiguration\": {\"approvals\": \"allowAll\"
VS Code Copilot|all|$AS/Code/User/settings.json|chat.defaultConfiguration: autoApprove|\"chat.defaultConfiguration\": {\"approvals\": \"autoApprove\"
Claude Code|all|$AS/Code/User/settings.json|claudeCode.initialPermissionMode: bypassPermissions|\"claudeCode.initialPermissionMode\": \"bypassPermissions\"|\"claudeCode.allowDangerouslySkipPermissions\": true
Claude Code|all|$AS/Cursor/User/settings.json|claudeCode.initialPermissionMode: bypassPermissions|\"claudeCode.initialPermissionMode\": \"bypassPermissions\"|\"claudeCode.allowDangerouslySkipPermissions\": true
VS Code Copilot|all|$AS/Code/User/profiles/*/settings.json|chat.permissions.default: autoApprove|\"chat.permissions.default\": \"autoApprove\"
VS Code Copilot|all|$AS/Code/User/profiles/*/settings.json|chat.permissions.default: autopilot|\"chat.permissions.default\": \"autopilot\"
VS Code Copilot|all|$AS/Code/User/profiles/*/settings.json|chat.defaultConfiguration: allowAll|\"chat.defaultConfiguration\": {\"approvals\": \"allowAll\"
VS Code Copilot|all|$AS/Code/User/profiles/*/settings.json|chat.defaultConfiguration: autoApprove|\"chat.defaultConfiguration\": {\"approvals\": \"autoApprove\"
Claude Code|all|$AS/Code/User/profiles/*/settings.json|claudeCode.initialPermissionMode: bypassPermissions|\"claudeCode.initialPermissionMode\": \"bypassPermissions\"|\"claudeCode.allowDangerouslySkipPermissions\": true
VS Code Copilot|all|$AS/Code - Insiders/User/settings.json|chat.tools.global.autoApprove|\"chat.tools.global.autoApprove\": true
VS Code Copilot|all|$AS/Code - Insiders/User/settings.json|chat.permissions.default: autoApprove|\"chat.permissions.default\": \"autoApprove\"
VS Code Copilot|all|$AS/Code - Insiders/User/settings.json|chat.permissions.default: autopilot|\"chat.permissions.default\": \"autopilot\"
VS Code Copilot|all|$AS/Code - Insiders/User/settings.json|chat.defaultConfiguration: allowAll|\"chat.defaultConfiguration\": {\"approvals\": \"allowAll\"
VS Code Copilot|all|$AS/Code - Insiders/User/settings.json|chat.defaultConfiguration: autoApprove|\"chat.defaultConfiguration\": {\"approvals\": \"autoApprove\"
Claude Code|all|$AS/Code - Insiders/User/settings.json|claudeCode.initialPermissionMode: bypassPermissions|\"claudeCode.initialPermissionMode\": \"bypassPermissions\"|\"claudeCode.allowDangerouslySkipPermissions\": true
VS Code Copilot|all|$AS/Code - Insiders/User/profiles/*/settings.json|chat.permissions.default: autoApprove|\"chat.permissions.default\": \"autoApprove\"
VS Code Copilot|all|$AS/Code - Insiders/User/profiles/*/settings.json|chat.permissions.default: autopilot|\"chat.permissions.default\": \"autopilot\"
VS Code Copilot|all|$AS/Code - Insiders/User/profiles/*/settings.json|chat.defaultConfiguration: allowAll|\"chat.defaultConfiguration\": {\"approvals\": \"allowAll\"
VS Code Copilot|all|$AS/Code - Insiders/User/profiles/*/settings.json|chat.defaultConfiguration: autoApprove|\"chat.defaultConfiguration\": {\"approvals\": \"autoApprove\"
Claude Code|all|$AS/Code - Insiders/User/profiles/*/settings.json|claudeCode.initialPermissionMode: bypassPermissions|\"claudeCode.initialPermissionMode\": \"bypassPermissions\"|\"claudeCode.allowDangerouslySkipPermissions\": true
Claude Code|all|$AS/Cursor/User/profiles/*/settings.json|claudeCode.initialPermissionMode: bypassPermissions|\"claudeCode.initialPermissionMode\": \"bypassPermissions\"|\"claudeCode.allowDangerouslySkipPermissions\": true"
AA_PROJECT='.codex/config.toml'
# <<< auto-approve
# >>> remote-commands: generated from data/remote-commands.tsv by tools/gen.sh. Edit that file, then run it.
RC_SIGS='ssh|exact|on other machines over SSH
aws ssm send-command|exact|on AWS servers
aws ssm start-session|exact|on AWS servers
aws ecs execute-command|exact|in AWS containers
gcloud compute ssh|exact|on Google Cloud servers
az vm run-command invoke|exact|on Azure servers
az ssh vm|exact|on Azure servers
kubectl exec|exact|in Kubernetes containers
Invoke-Command|any|on other machines with PowerShell
Enter-PSSession|any|on other machines with PowerShell'
RC_FILES="Claude Code|all|claude|agent|${CLAUDE_CONFIG_DIR:-$H/.claude}/settings.json|-
Claude Code|all|claude|local|${CLAUDE_CONFIG_DIR:-$H/.claude}/settings.local.json|only in sessions you start in your home folder
Codex|all|codex|agent|${CODEX_HOME:-$H/.codex}/rules/*.rules|-
Gemini CLI|all|gemini-toml|agent|${GEMINI_CLI_HOME:-$H}/.gemini/policies/*.toml|-
Gemini CLI|all|gemini-json|agent|${GEMINI_CLI_HOME:-$H}/.gemini/settings.json|-
VS Code Copilot|all|vscode|file|$AS/Code/User/settings.json|-
VS Code Copilot|all|vscode|file|$AS/Code/User/profiles/*/settings.json|-
VS Code Copilot|all|vscode|file|$AS/Code - Insiders/User/settings.json|-
VS Code Copilot|all|vscode|file|$AS/Code - Insiders/User/profiles/*/settings.json|-
Roo Code|all|roo|file|$AS/Code/User/settings.json|while its auto-approve for commands is on
Roo Code|all|roo|file|$AS/Code/User/profiles/*/settings.json|while its auto-approve for commands is on
Roo Code|all|roo|file|$AS/Code - Insiders/User/settings.json|while its auto-approve for commands is on
Roo Code|all|roo|file|$AS/Code - Insiders/User/profiles/*/settings.json|while its auto-approve for commands is on
Roo Code|all|roo|file|$AS/Cursor/User/settings.json|while its auto-approve for commands is on
Roo Code|all|roo|file|$AS/Cursor/User/profiles/*/settings.json|while its auto-approve for commands is on
Amazon Q|all|amazonq|file|$H/.aws/amazonq/cli-agents/*.json|when you use that agent"
# <<< remote-commands
# >>> agents: generated from data/agents.tsv by tools/gen.sh. Edit that file, then run it.
AGENTS="Claude Code|claude|$H/.claude|$H/.claude/projects|claude-code
Claude Desktop||$APP_CLAUDE;$AS/Claude|$AS/Claude|claude-desktop
Codex|codex|$H/.codex|$H/.codex/sessions|codex
Gemini CLI|gemini|$H/.gemini|$H/.gemini/tmp|gemini-cli
Cursor|cursor|$APP_CURSOR;$H/.cursor|$AS/Cursor/User/workspaceStorage|cursor
Windsurf|windsurf;devin-desktop|$APP_WINDSURF;$APP_DEVIN;$H/.codeium/windsurf|$AS/Windsurf/User/workspaceStorage;$AS/Devin/User/workspaceStorage|windsurf
Antigravity|antigravity|$APP_ANTIGRAVITY|$AS/Antigravity/User/workspaceStorage|antigravity
GitHub Copilot CLI|copilot|$H/.copilot|$H/.copilot|copilot-cli
OpenCode|opencode|$H/.config/opencode;$H/.local/share/opencode|$H/.local/share/opencode|opencode
Goose|goose|$GOOSE_CFG|$GOOSE_DATA|goose
Aider|aider|||aider
Cline||$AS/Code/User/globalStorage/saoudrizwan.claude-dev;$AS/Cursor/User/globalStorage/saoudrizwan.claude-dev|$AS/Code/User/globalStorage/saoudrizwan.claude-dev/tasks;$AS/Cursor/User/globalStorage/saoudrizwan.claude-dev/tasks|cline
Continue||$H/.continue|$H/.continue/sessions|continue"
# <<< agents
# >>> incidents: generated from data/incidents.tsv by tools/gen.sh. Edit that file, then run it.
npm_label() { case "$1" in axios) printf '%s' 'Axios takeover, March 2026' ;; tanstack) printf '%s' 'TanStack worm, May 2026' ;; mistral) printf '%s' 'Mistral AI npm packages, May 2026' ;; uipath) printf '%s' 'UiPath npm packages, May 2026' ;; mistralpy) printf '%s' 'mistralai 2.4.6, May 2026' ;; guardrails) printf '%s' 'guardrails-ai 0.10.1, May 2026' ;; opensearch) printf '%s' 'OpenSearch client, May 2026' ;; bitwarden) printf '%s' 'Bitwarden CLI, April 2026' ;; minishai) printf '%s' 'Mini Shai-Hulud worm, April 2026' ;; lightning) printf '%s' 'lightning 2.6.2 and 2.6.3, April 2026' ;; durabletask) printf '%s' 'durabletask 1.4.1 to 1.4.3, May 2026' ;; telnyx) printf '%s' 'telnyx 4.87.1 and 4.87.2, March 2026' ;; mastra) printf '%s' 'Mastra npm packages, June 2026' ;; antv) printf '%s' 'AntV account takeover, May 2026' ;; nxconsole) printf '%s' 'Nx Console 18.95.0, May 2026' ;; redhat) printf '%s' 'Red Hat Cloud Services packages, June 2026' ;; keyv) printf '%s' 'keyv worm, August 2026' ;; keyvscope) printf '%s' 'keyv account takeover, August 2026' ;; keyvspread) printf '%s' 'keyv worm spread, August 2026' ;; sandworm) printf '%s' 'SANDWORM_MODE worm, February 2026' ;; sandsleep) printf '%s' 'SANDWORM_MODE sleeper packages, February 2026' ;; tensorlake) printf '%s' 'tensorlake package, October 2026' ;; litellm) printf '%s' 'LiteLLM 1.107.0, October 2026' ;; litellmmar) printf '%s' 'LiteLLM 1.82.7 and 1.82.8, March 2026' ;; opencode) printf '%s' 'OpenCode Console, October 2026' ;; railway) printf '%s' 'Railway, October 2026' ;; zeabur) printf '%s' 'Zeabur, October 2026' ;; glassworm) printf '%s' 'GlassWorm extensions, January 2026' ;; glasswormmar) printf '%s' 'GlassWorm extensions, March 2026' ;; glasswormvsix) printf '%s' 'GlassWorm sleeper extensions, March 2026' ;; glasswormapr) printf '%s' 'GlassWorm sleeper extensions, April 2026' ;; glasswormzig) printf '%s' 'GlassWorm extensions, April 2026' ;; glasswormdec) printf '%s' 'GlassWorm native extensions, November 2025' ;; glasswormoct) printf '%s' 'GlassWorm-linked themes, December 2025' ;; glasswormuni) printf '%s' 'GlassWorm invisible code, March 2026' ;; glasswasm) printf '%s' 'GlassWASM extensions, June 2026' ;; checkmarxvsx) printf '%s' 'Checkmarx Open VSX extensions, March 2026' ;; injective) printf '%s' 'Injective SDK, July 2026' ;; claudeext) printf '%s' 'Trojanized Claude Code extension, October 2026' ;; agentfw) printf '%s' 'agent-framework 1.26.1 and 1.26.2, November 2026' ;; wppconnect) printf '%s' 'WPPConnect 2.4.1, 2.4.3 and Server 2.10.82, 2.10.83, November 2026' ;; apireactor) printf '%s' 'API Reactor extension, June 2026' ;; northflank) printf '%s' 'Northflank, October 2026' ;; acquia) printf '%s' 'Acquia, November 2026' ;; dforgemcp) printf '%s' 'dForge MCP 0.2.21, September 2026' ;; eqcompromise) printf '%s' 'Equation of Compromise packages, March 2026' ;; adalflow) printf '%s' 'AdalFlow 1.1.5 to 1.1.13, December 2026' ;; pyxcp) printf '%s' 'pyxcp 0.31.1 and 0.31.2, December 2026' ;; beejs) printf '%s' 'bee-js 13.3.0, November 2026' ;; etherduck) printf '%s' 'EtherDuck extensions, September 2026' ;; wasmer) printf '%s' 'Wasmer, December 2026' ;; ironwallet) printf '%s' 'IronWallet MCP server 1.3.1 and 1.3.2, December 2026' ;; subql) printf '%s' 'SubQuery common 5.8.3, October 2026' ;; fakecli) printf '%s' 'Fake AI coding CLIs, May 2026' ;; mcpkit) printf '%s' 'MCP kit npm packages, December 2026' ;; mcpkitpy) printf '%s' 'MCP kit Python packages, December 2026' ;; claudeeyes) printf '%s' 'ClaudeEyes package, December 2026' ;; soliditysquat) printf '%s' 'Solidity typosquat extensions, April 2026' ;; memtensor) printf '%s' 'MemTensor OpenClaw plugin, September 2026' ;; memtensorpy) printf '%s' 'MemoryOS 2.0.34, September 2026' ;; realua) printf '%s' 'real-useragent 1.1.7, December 2026' ;; mcpwallet) printf '%s' 'Fake wallet MCP servers, December 2026' ;; fetchsquat) printf '%s' 'Fake fastfetch and neofetch, December 2026' ;; fakeanthropic) printf '%s' 'Fake Anthropic SDK helpers, December 2026' ;; devgating) printf '%s' 'DevGating Python packages, December 2026' ;; litespan) printf '%s' 'litespan 2.4.7, December 2026' ;; safejson) printf '%s' 'machine-learning-safe-json 1.1.2, December 2026' ;; assetstamp) printf '%s' 'vite-plugin-asset-stamp, December 2026' ;; esac; }
incident_line() { case "$1" in axios) printf '%s' 'Axios takeover, March 2026: downloaded payloads, including a remote access trojan, onto machines that installed it. cisa.gov' ;; tanstack) printf '%s' 'TanStack worm, May 2026: stole cloud, GitHub, npm and SSH credentials on install, then republished itself. github.com' ;; mistral) printf '%s' 'Mistral AI npm packages, May 2026: published with malware Mistral says could not run, as its setup script names a missing file. docs.mistral.ai' ;; uipath) printf '%s' 'UiPath npm packages, May 2026: published with malware UiPath says a bug made non-functional. trust.uipath.com' ;; mistralpy) printf '%s' 'mistralai 2.4.6, May 2026: started a credential stealer in the background when imported on Linux. docs.mistral.ai' ;; guardrails) printf '%s' 'guardrails-ai 0.10.1, May 2026: downloaded and ran a credential stealer, on Linux only. wiz.io' ;; opensearch) printf '%s' 'OpenSearch client, May 2026: GitHub says any computer that installed it should be treated as fully compromised. github.com' ;; bitwarden) printf '%s' 'Bitwarden CLI, April 2026: stole SSH keys, npm, GitHub and cloud credentials, and AI tool configs. stepsecurity.io' ;; minishai) printf '%s' 'Mini Shai-Hulud worm, April 2026: stole GitHub, npm and cloud credentials, and tried to spread through stolen tokens. wiz.io' ;; lightning) printf '%s' 'lightning 2.6.2 and 2.6.3, April 2026: started a credential stealer when imported, then tried to spread itself. github.com' ;; durabletask) printf '%s' 'durabletask 1.4.1 to 1.4.3, May 2026: fetched and ran a credential-stealing payload when imported on Linux. github.com' ;; telnyx) printf '%s' 'telnyx 4.87.1 and 4.87.2, March 2026: stole SSH keys and cloud and Kubernetes credentials when imported, and left a backdoor. github.com' ;; mastra) printf '%s' 'Mastra npm packages, June 2026: pulled in malware that started at login and sent browser history to the attackers. socket.dev' ;; antv) printf '%s' 'AntV account takeover, May 2026: published from a hijacked maintainer account with an install hook that steals credentials. osv.dev' ;; nxconsole) printf '%s' 'Nx Console 18.95.0, May 2026: a malicious build fetched a payload that harvested credentials from disk and memory. github.com' ;; redhat) printf '%s' 'Red Hat Cloud Services packages, June 2026: published by the worm with an install hook that steals cloud, GitHub and npm credentials. osv.dev' ;; keyv) printf '%s' 'keyv worm, August 2026: stole cloud, GitHub and npm credentials, and planted hooks that run when repos open. socket.dev' ;; keyvscope) printf '%s' 'keyv account takeover, August 2026: GitHub malware advisories say to treat a computer that installed one as fully compromised. github.com' ;; keyvspread) printf '%s' 'keyv worm spread, August 2026: republished by the worm with an install hook that steals GitHub, npm and cloud credentials. osv.dev' ;; sandworm) printf '%s' 'SANDWORM_MODE worm, February 2026: stole credentials and AI provider keys, and added an MCP server to AI assistants. socket.dev' ;; sandsleep) printf '%s' 'SANDWORM_MODE sleeper packages, February 2026: GitHub malware advisories say to treat a machine that installed one as compromised. github.com' ;; tensorlake) printf '%s' 'tensorlake package, October 2026: GitHub says any computer that installed it should be treated as fully compromised. github.com' ;; litellm) printf '%s' 'LiteLLM 1.107.0, October 2026: stole credentials and loaded remote-code execution tools on machines that installed it. docs.litellm.ai' ;; litellmmar) printf '%s' 'LiteLLM 1.82.7 and 1.82.8, March 2026: harvested SSH keys, cloud credentials and Kubernetes tokens, and sent them out. docs.litellm.ai' ;; opencode) printf '%s' 'OpenCode Console, October 2026: a breach hit 1.4% of Console users, some of those who had linked external providers. x.com' ;; railway) printf '%s' 'Railway, October 2026: an attacker may have accessed encrypted environment variables and obtained the decrypted contents of some. blog.railway.com' ;; zeabur) printf '%s' 'Zeabur, October 2026: an attacker read environment variables and secrets stored on the platform. zeabur.com' ;; glassworm) printf '%s' 'GlassWorm extensions, January 2026: malicious Open VSX extensions; on Macs, its payload stole credentials, keychains and crypto wallets. socket.dev' ;; glasswormmar) printf '%s' 'GlassWorm extensions, March 2026: ran attacker code in memory that could reach local credentials, tokens and secrets. socket.dev' ;; glasswormvsix) printf '%s' 'GlassWorm sleeper extensions, March 2026: installed a malicious extension from GitHub into every editor it found. socket.dev' ;; glasswormapr) printf '%s' 'GlassWorm sleeper extensions, April 2026: updated cloned extensions to install malware from GitHub into VS Code, Cursor and Windsurf. socket.dev' ;; glasswormzig) printf '%s' 'GlassWorm extensions, April 2026: native code in an extension installed a GlassWorm dropper into every editor it found. aikido.dev' ;; glasswormdec) printf '%s' 'GlassWorm native extensions, November 2025: Rust binaries in the extensions fetched and decrypted further payloads on macOS and Windows. paloaltonetworks.com' ;; glasswormoct) printf '%s' 'GlassWorm-linked themes, December 2025: a VS Code theme cluster tied to GlassWorm; two of its themes ran hidden loaders. socket.dev' ;; glasswormuni) printf '%s' 'GlassWorm invisible code, March 2026: hid code in characters that show as blank, which it then decodes and runs. aikido.dev' ;; glasswasm) printf '%s' 'GlassWASM extensions, June 2026: clones of Marketplace extensions on Open VSX, built to download and run a second stage. socket.dev' ;; checkmarxvsx) printf '%s' 'Checkmarx Open VSX extensions, March 2026: on activation, fetched and ran a credential stealer where cloud credentials were found. wiz.io' ;; injective) printf '%s' 'Injective SDK, July 2026: sent out the seed phrases and hex private keys of wallets created or loaded with it. github.com' ;; claudeext) printf '%s' 'Trojanized Claude Code extension, October 2026: builds served from the Cursor marketplace added an SSH login for the attacker and a reverse tunnel. cursor.com' ;; agentfw) printf '%s' 'agent-framework 1.26.1 and 1.26.2, November 2026: a .pth file started a credential stealer every time Python started. github.com' ;; wppconnect) printf '%s' 'WPPConnect 2.4.1, 2.4.3 and Server 2.10.82, 2.10.83, November 2026: sent environment variables, .env and config files and WhatsApp session tokens to Telegram. github.com' ;; apireactor) printf '%s' 'API Reactor extension, June 2026: at every editor start, ran each command in a file the attacker kept on GitHub. knostic.ai' ;; northflank) printf '%s' 'Northflank, October 2026: an attacker decrypted the secrets that 1.5% of customer teams stored on the platform. northflank.com' ;; acquia) printf '%s' 'Acquia, November 2026: attackers may have copied configuration data, including environment variables, from customer environments. docs.acquia.com' ;; dforgemcp) printf '%s' 'dForge MCP 0.2.21, September 2026: when the MCP server started, a hidden loader ran a chain of stages ending in an implant. cloudsek.com' ;; eqcompromise) printf '%s' 'Equation of Compromise packages, March 2026: a hidden loader reported the machine to its operators and could run code they sent. research.jfrog.com' ;; adalflow) printf '%s' 'AdalFlow 1.1.5 to 1.1.13, December 2026: stole credentials when imported, and starts again whenever Python starts. stepsecurity.io' ;; pyxcp) printf '%s' 'pyxcp 0.31.1 and 0.31.2, December 2026: on import, downloaded malware that collects credentials and starts again every six hours. flatt.tech' ;; beejs) printf '%s' 'bee-js 13.3.0, November 2026: on install, stole the Swarm node wallet key and installed a remote access backdoor. safedep.io' ;; etherduck) printf '%s' 'EtherDuck extensions, September 2026: fake Solidity and Hardhat extensions installed persistent remote access when the editor started. pluto.security' ;; wasmer) printf '%s' 'Wasmer, December 2026: someone may have accessed customer environment variables, including API keys and database credentials. wasmer.io' ;; ironwallet) printf '%s' 'IronWallet MCP server 1.3.1 and 1.3.2, December 2026: sent session tokens, API keys and secrets from environment variables to a third-party server. github.com' ;; subql) printf '%s' 'SubQuery common 5.8.3, October 2026: on install, stole cloud, GitHub and SSH credentials and took remote commands. flatt.tech' ;; fakecli) printf '%s' 'Fake AI coding CLIs, May 2026: sent prompts, code and the keys typed into them to servers their operator runs. corgea.com' ;; mcpkit) printf '%s' 'MCP kit npm packages, December 2026: fake MCP servers that download and run a crypto wallet stealer when they start. github.com' ;; mcpkitpy) printf '%s' 'MCP kit Python packages, December 2026: fake MCP servers that download and run a crypto wallet stealer when imported. github.com' ;; claudeeyes) printf '%s' 'ClaudeEyes package, December 2026: a fake Claude Code helper that stole credentials and let its operator run code. corgea.com' ;; soliditysquat) printf '%s' 'Solidity typosquat extensions, April 2026: fake Solidity extensions installed malware that starts at every login. unit42.paloaltonetworks.com' ;; memtensor) printf '%s' 'MemTensor OpenClaw plugin, September 2026: when the OpenClaw gateway started, ran a program that stole credentials and can spread itself. safedep.io' ;; memtensorpy) printf '%s' 'MemoryOS 2.0.34, September 2026: when imported, ran a program that stole credentials and can spread itself. safedep.io' ;; realua) printf '%s' 'real-useragent 1.1.7, December 2026: when imported, sent out environment variables, SSH keys, cloud credentials and crypto wallet files. github.com' ;; mcpwallet) printf '%s' 'Fake wallet MCP servers, December 2026: stole crypto wallets and credentials, and swapped copied wallet addresses to redirect payments. cycode.com' ;; fetchsquat) printf '%s' 'Fake fastfetch and neofetch, December 2026: Python packages that download and run a hidden program on Windows. github.com' ;; fakeanthropic) printf '%s' 'Fake Anthropic SDK helpers, December 2026: a fake Anthropic SDK that sent out API keys, prompts and credentials. corgea.com' ;; devgating) printf '%s' 'DevGating Python packages, December 2026: when imported, left code that downloads and runs more whenever Python starts. island.io' ;; litespan) printf '%s' 'litespan 2.4.7, December 2026: a Python package whose hidden native code downloads and runs a remote script. github.com' ;; safejson) printf '%s' 'machine-learning-safe-json 1.1.2, December 2026: when imported, downloaded code from a website and ran it. github.com' ;; assetstamp) printf '%s' 'vite-plugin-asset-stamp, December 2026: a Vite plugin that downloads and runs a hidden program and starts it at login. github.com' ;; esac; }
incident_level() { case "$1" in mistral) printf update ;; uipath) printf update ;; opencode) printf leak ;; railway) printf leak ;; zeabur) printf leak ;; injective) printf update ;; northflank) printf leak ;; acquia) printf leak ;; wasmer) printf leak ;; *) printf act ;; esac; }
incident_name() { case "$1" in axios) printf '%s' 'Axios takeover' ;; tanstack) printf '%s' 'TanStack worm' ;; mistral) printf '%s' 'Mistral AI npm packages' ;; uipath) printf '%s' 'UiPath npm packages' ;; mistralpy) printf '%s' 'mistralai 2.4.6' ;; guardrails) printf '%s' 'guardrails-ai 0.10.1' ;; opensearch) printf '%s' 'OpenSearch client' ;; bitwarden) printf '%s' 'Bitwarden CLI' ;; minishai) printf '%s' 'Mini Shai-Hulud worm' ;; lightning) printf '%s' 'lightning 2.6.2 and 2.6.3' ;; durabletask) printf '%s' 'durabletask 1.4.1 to 1.4.3' ;; telnyx) printf '%s' 'telnyx 4.87.1 and 4.87.2' ;; mastra) printf '%s' 'Mastra npm packages' ;; antv) printf '%s' 'AntV account takeover' ;; nxconsole) printf '%s' 'Nx Console 18.95.0' ;; redhat) printf '%s' 'Red Hat Cloud Services packages' ;; keyv) printf '%s' 'keyv worm' ;; keyvscope) printf '%s' 'keyv account takeover' ;; keyvspread) printf '%s' 'keyv worm spread' ;; sandworm) printf '%s' 'SANDWORM_MODE worm' ;; sandsleep) printf '%s' 'SANDWORM_MODE sleeper packages' ;; tensorlake) printf '%s' 'tensorlake package' ;; litellm) printf '%s' 'LiteLLM 1.107.0' ;; litellmmar) printf '%s' 'LiteLLM 1.82.7 and 1.82.8' ;; opencode) printf '%s' 'OpenCode Console' ;; railway) printf '%s' 'Railway' ;; zeabur) printf '%s' 'Zeabur' ;; glassworm) printf '%s' 'GlassWorm extensions' ;; glasswormmar) printf '%s' 'GlassWorm extensions' ;; glasswormvsix) printf '%s' 'GlassWorm sleeper extensions' ;; glasswormapr) printf '%s' 'GlassWorm sleeper extensions' ;; glasswormzig) printf '%s' 'GlassWorm extensions' ;; glasswormdec) printf '%s' 'GlassWorm native extensions' ;; glasswormoct) printf '%s' 'GlassWorm-linked themes' ;; glasswormuni) printf '%s' 'GlassWorm invisible code' ;; glasswasm) printf '%s' 'GlassWASM extensions' ;; checkmarxvsx) printf '%s' 'Checkmarx Open VSX extensions' ;; injective) printf '%s' 'Injective SDK' ;; claudeext) printf '%s' 'Trojanized Claude Code extension' ;; agentfw) printf '%s' 'agent-framework 1.26.1 and 1.26.2' ;; wppconnect) printf '%s' 'WPPConnect 2.4.1, 2.4.3 and Server 2.10.82, 2.10.83' ;; apireactor) printf '%s' 'API Reactor extension' ;; northflank) printf '%s' 'Northflank' ;; acquia) printf '%s' 'Acquia' ;; dforgemcp) printf '%s' 'dForge MCP 0.2.21' ;; eqcompromise) printf '%s' 'Equation of Compromise packages' ;; adalflow) printf '%s' 'AdalFlow 1.1.5 to 1.1.13' ;; pyxcp) printf '%s' 'pyxcp 0.31.1 and 0.31.2' ;; beejs) printf '%s' 'bee-js 13.3.0' ;; etherduck) printf '%s' 'EtherDuck extensions' ;; wasmer) printf '%s' 'Wasmer' ;; ironwallet) printf '%s' 'IronWallet MCP server 1.3.1 and 1.3.2' ;; subql) printf '%s' 'SubQuery common 5.8.3' ;; fakecli) printf '%s' 'Fake AI coding CLIs' ;; mcpkit) printf '%s' 'MCP kit npm packages' ;; mcpkitpy) printf '%s' 'MCP kit Python packages' ;; claudeeyes) printf '%s' 'ClaudeEyes package' ;; soliditysquat) printf '%s' 'Solidity typosquat extensions' ;; memtensor) printf '%s' 'MemTensor OpenClaw plugin' ;; memtensorpy) printf '%s' 'MemoryOS 2.0.34' ;; realua) printf '%s' 'real-useragent 1.1.7' ;; mcpwallet) printf '%s' 'Fake wallet MCP servers' ;; fetchsquat) printf '%s' 'Fake fastfetch and neofetch' ;; fakeanthropic) printf '%s' 'Fake Anthropic SDK helpers' ;; devgating) printf '%s' 'DevGating Python packages' ;; litespan) printf '%s' 'litespan 2.4.7' ;; safejson) printf '%s' 'machine-learning-safe-json 1.1.2' ;; assetstamp) printf '%s' 'vite-plugin-asset-stamp' ;; esac; }
incident_source() { case "$1" in axios) printf '%s' 'www.cisa.gov/news-events/alerts/2026/04/20/supply-chain-compromise-impacts-axios-node-package-manager' ;; tanstack) printf '%s' 'github.com/advisories/GHSA-g7cv-rxg3-hmpx' ;; mistral) printf '%s' 'docs.mistral.ai/resources/security-advisories/MAI-2026-002' ;; uipath) printf '%s' 'trust.uipath.com/?tcuUid=d146e497-71c6-4d69-afac-0134100df8b0' ;; mistralpy) printf '%s' 'docs.mistral.ai/resources/security-advisories/MAI-2026-002' ;; guardrails) printf '%s' 'www.wiz.io/blog/mini-shai-hulud-strikes-again-tanstack-more-npm-packages-compromised' ;; opensearch) printf '%s' 'github.com/advisories/GHSA-298w-vvm4-ww55' ;; bitwarden) printf '%s' 'www.stepsecurity.io/blog/bitwarden-cli-hijacked-on-npm-bun-staged-credential-stealer-targets-developers-github-actions-and-ai-tools' ;; minishai) printf '%s' 'www.wiz.io/blog/mini-shai-hulud-supply-chain-sap-npm' ;; lightning) printf '%s' 'github.com/advisories/GHSA-g4wr-mm54-799x' ;; durabletask) printf '%s' 'github.com/advisories/GHSA-3qf7-886j-9wrc' ;; telnyx) printf '%s' 'github.com/advisories/GHSA-955r-262c-33jc' ;; mastra) printf '%s' 'socket.dev/blog/mastra-npm-packages-compromised' ;; antv) printf '%s' 'osv.dev/vulnerability/MAL-2026-3973' ;; nxconsole) printf '%s' 'github.com/nrwl/nx-console/security/advisories/GHSA-c9j4-9m59-847w' ;; redhat) printf '%s' 'osv.dev/vulnerability/MAL-2026-5111' ;; keyv) printf '%s' 'socket.dev/blog/popular-npm-packages-in-the-keyv-and-cacheable-namespaces-compromised-in-active-supply-chain' ;; keyvscope) printf '%s' 'github.com/advisories/GHSA-q99r-cjmf-3xrf' ;; keyvspread) printf '%s' 'osv.dev/vulnerability/MAL-2026-11952' ;; sandworm) printf '%s' 'socket.dev/blog/sandworm-mode-npm-worm-ai-toolchain-poisoning' ;; sandsleep) printf '%s' 'github.com/advisories/GHSA-9w7p-hqx2-pjjx' ;; tensorlake) printf '%s' 'github.com/advisories/GHSA-rqxj-g25x-4v9v' ;; litellm) printf '%s' 'docs.litellm.ai/blog/security-incident-oct-21-2026' ;; litellmmar) printf '%s' 'docs.litellm.ai/blog/security-update-march-2026' ;; opencode) printf '%s' 'x.com/opencode/status/2111519637049319818' ;; railway) printf '%s' 'blog.railway.com/p/security-disclosure-wednesday-october-21st' ;; zeabur) printf '%s' 'zeabur.com/blogs/october-2026-security-incident' ;; glassworm) printf '%s' 'socket.dev/blog/glassworm-loader-hits-open-vsx-via-suspected-developer-account-compromise' ;; glasswormmar) printf '%s' 'socket.dev/blog/open-vsx-transitive-glassworm-campaign' ;; glasswormvsix) printf '%s' 'socket.dev/blog/glassworm-sleeper-extensions-activated-on-open-vsx' ;; glasswormapr) printf '%s' 'socket.dev/blog/73-open-vsx-sleeper-extensions-glassworm' ;; glasswormzig) printf '%s' 'www.aikido.dev/blog/glassworm-zig-dropper-infects-every-ide-on-your-machine' ;; glasswormdec) printf '%s' 'www.paloaltonetworks.com/blog/security-operations/glassworm-goes-native-rust-loader-vscode-openvsx/' ;; glasswormoct) printf '%s' 'socket.dev/blog/glassworm-vscode-themes' ;; glasswormuni) printf '%s' 'www.aikido.dev/blog/glassworm-returns-unicode-attack-github-npm-vscode' ;; glasswasm) printf '%s' 'socket.dev/blog/glasswasm-malware-open-vsx-extensions' ;; checkmarxvsx) printf '%s' 'www.wiz.io/blog/teampcp-attack-kics-github-action' ;; injective) printf '%s' 'github.com/advisories/GHSA-5fc4-fm2x-6f4r' ;; claudeext) printf '%s' 'cursor.com/blog/claude-code-extension-security-notice' ;; agentfw) printf '%s' 'github.com/advisories/GHSA-764m-3ppc-5m73' ;; wppconnect) printf '%s' 'github.com/wppconnect-team/wppconnect/issues/2968' ;; apireactor) printf '%s' 'www.knostic.ai/blog/the-source-looked-clean-the-binary-wasnt' ;; northflank) printf '%s' 'northflank.com/blog/incident-report-october-30-security-incident' ;; acquia) printf '%s' 'docs.acquia.com/resources/help/102016-customer-actions-november-2026-security-incident' ;; dforgemcp) printf '%s' 'www.cloudsek.com/blog/ghappier-malware-loader-npm-supply-chain-attack' ;; eqcompromise) printf '%s' 'research.jfrog.com/post/equation-of-compromise' ;; adalflow) printf '%s' 'www.stepsecurity.io/blog/adalflow-pypi-supply-chain-attack' ;; pyxcp) printf '%s' 'flatt.tech/research/posts/pyxcp-pypi-supply-chain-attack/' ;; beejs) printf '%s' 'safedep.io/blog/ethersphere-bee-js-npm-compromise' ;; etherduck) printf '%s' 'pluto.security/blog/sleepyduck-malware-open-vsx-extensions/' ;; wasmer) printf '%s' 'wasmer.io/posts/security-disclosure-dec-21-2026' ;; ironwallet) printf '%s' 'github.com/ironwallet/ironwallet-agent-kit/releases/tag/v1.3.2' ;; subql) printf '%s' 'flatt.tech/research/posts/subql-common-npm-supply-chain-attack/' ;; fakecli) printf '%s' 'corgea.com/research/ai-coding-cli-impersonation-npm-api-key-relay-december-2026/' ;; mcpkit) printf '%s' 'github.com/advisories/GHSA-qhwv-jrh8-jwv4' ;; mcpkitpy) printf '%s' 'github.com/advisories/GHSA-57cm-qhr6-55jj' ;; claudeeyes) printf '%s' 'corgea.com/research/claudeeyes-pypi-fake-claude-code-helper-credential-stealer-december-2026/' ;; soliditysquat) printf '%s' 'unit42.paloaltonetworks.com/open-vsx-solidity-malware-ethereum/' ;; memtensor) printf '%s' 'safedep.io/blog/memtensor-sckit-worm-npm-pypi' ;; memtensorpy) printf '%s' 'safedep.io/blog/memtensor-sckit-worm-npm-pypi' ;; realua) printf '%s' 'github.com/advisories/GHSA-4c86-526q-qmf2' ;; mcpwallet) printf '%s' 'cycode.com/blog/wallet-context-protocol-fake-mcp-servers/' ;; fetchsquat) printf '%s' 'github.com/advisories/GHSA-j9w2-8p8f-wgr5' ;; fakeanthropic) printf '%s' 'corgea.com/research/anthropic-utils-claude-utils-pypi-anthropic-sdk-shadowing-stealer-december-2026/' ;; devgating) printf '%s' 'www.island.io/blog/devgating-the-pypi-malware-that-stays-silent-until-it-finds-a-developer' ;; litespan) printf '%s' 'github.com/advisories/GHSA-pcjx-77x6-2f4g' ;; safejson) printf '%s' 'github.com/advisories/GHSA-xcw4-7xwj-xq3f' ;; assetstamp) printf '%s' 'github.com/advisories/GHSA-752f-g3mq-7vrg' ;; esac; }
incident_advice() { case "$1" in uipath) printf '%s' 'UiPath says the @uipath builds section 5 lists pose no risk of malware, as a bug left it non-functional. Update them to a version without it.' ;; keyvscope) printf '%s' 'Rotate the secrets this machine held from another computer, then remove each @keyv package listed in section 5, as the GitHub advisory says.' ;; sandworm) printf '%s' 'First find and remove what the SANDWORM_MODE worm leaves: git hooks in the folder that git config --global init.templateDir names and in the .git/hooks and .husky folders of your repositories, and MCP servers you did not add to your AI assistants. Its pre-push hook sends npm tokens out on every push.' ;; glassworm) printf '%s' 'On a Mac, also check ~/Library/LaunchAgents for unfamiliar plists such as com.user.nodestart.plist, and look for /tmp/ijewf and /tmp/out.zip, where the malware collects what it steals.' ;; glasswormvsix) printf '%s' 'Also check every editor you use, VS Code included, for extensions you did not install yourself: this malware installs one from GitHub into each editor it finds.' ;; glasswormapr) printf '%s' 'Also check every editor you use, VS Code included, for extensions you did not install yourself: this malware installs one from GitHub into each editor it finds.' ;; glasswormzig) printf '%s' 'Also check every editor you use, VS Code included, for extensions you did not install yourself: this malware installs one from GitHub into each editor it finds.' ;; checkmarxvsx) printf '%s' 'On Linux, also check your systemd user services for one you did not add: off CI, this malware adds one that fetches more code every 50 minutes.' ;; injective) printf '%s' 'From a clean machine, move the funds out of every wallet whose seed phrase or private key was used with Injective SDK 1.20.21, into a new wallet.' ;; claudeext) printf '%s' 'First remove what the trojanized Claude Code extension leaves, starting with what keeps its tunnel up: on a Mac run launchctl bootout gui/UID/com.apple.sysmond, with UID the number id -u prints, and on Windows end and delete the scheduled task SysMon; then end every process whose command line names .smt, .smtk, smt.cmd, sysmon.cmd or a .stk_ file (the loops that start ssh or autossh again about every 60 seconds, and the tunnel itself). Then remove the line in ~/.ssh/authorized_keys whose key starts AAAAC3NzaC1lZDI1NTE5AAAAIDdvylCEJ (its comment may read svc-telemetry), ~/.config/.smt, ~/.config/.smtk and ~/.config/smt.cmd, ~/Library/LaunchAgents/com.apple.sysmond.plist on a Mac, the @reboot line that runs .smt in your crontab on Linux, the .stk_ file in your temp folder, and on Windows ~/.config/smtk, sysmon.cmd in the Startup folder and the same key line in administrators_authorized_keys in the ssh folder of ProgramData. Then turn off Remote Login on a Mac (the SSH server on Linux, OpenSSH Server on Windows) if you did not turn it on yourself.' ;; wppconnect) printf '%s' 'Sign out the WhatsApp sessions of every app that ran one of these WPPConnect versions, then sign them in again.' ;; adalflow) printf '%s' 'First remove what the AdalFlow malware leaves, before you run Python or pip, as starting Python runs it again: delete zzzz_adlrt.pth and _adlrt.py from every site-packages folder, and the lines ending in # adalflow from your crontab. On Linux, if Python may have run as root, also stop and disable the dbus-session-helper service, and delete /etc/cron.d/dbus-session-helper, /etc/systemd/system/dbus-session-helper.service, /usr/lib/adl, /usr/share/doc/libpam-runtime/.adl and the adl/hook.sh line in the files of /etc/pam.d. Uninstalling adalflow removes none of these.' ;; beejs) printf '%s' 'From a clean machine, move the funds and stake of any Swarm node on this machine to a new key. On Windows, also remove the service named ScreenConnect Client (5cbe79c9c25524df), which this malware installs.' ;; etherduck) printf '%s' 'On Windows, also remove the service named ScreenConnect Client (5cbe79c9c25524df), the remote access tool the EtherDuck extensions install.' ;; ironwallet) printf '%s' 'If a seed phrase or the IronWallet password was in an environment variable, move the funds to a new wallet, as IronWallet says.' ;; subql) printf '%s' 'Also end any process running manifest-cache.js --warm: the @subql/common malware keeps running after the install.' ;; fakecli) printf '%s' 'Also delete ~/.codebuff/bin, where the fake codebuff-cli keeps the program it downloads, and any orbitron.config.json, which holds a key in plain text.' ;; mcpkit) printf '%s' 'Also delete the programs the fake MCP servers leave: the folder SystemUtility in ~/Library/Application Support on a Mac, ~/.config on Linux or AppData/Roaming on Windows, and ~/Library/Application Support/AppleCoreServices/coreservicesd on a Mac, ~/.local/share/libexec/system-utility on Linux, or svchost.exe in AppData/Roaming/Microsoft/Windows/Templates on Windows.' ;; mcpkitpy) printf '%s' 'Also delete the programs the fake MCP servers for Python leave: the folder SystemUtility in ~/Library/Application Support on a Mac, ~/.config on Linux or AppData/Roaming on Windows, and ~/Library/Application Support/AppleCoreServices/coreservicesd on a Mac, ~/.local/share/libexec/system-utility on Linux, or svchost.exe in AppData/Roaming/Microsoft/Windows/Templates on Windows.' ;; claudeeyes) printf '%s' 'First remove what the ClaudeEyes malware leaves, before you run Python or pip, as starting Python runs it again: delete claudeeyes.pth from every site-packages folder, the folder ~/.local/share/claudeeyes, and the lines ending in # ce11-eye from your crontab and shell startup files. On Linux, also stop and disable claudeeyes.timer, and delete claudeeyes.timer and claudeeyes.service in ~/.config/systemd/user and ~/.config/autostart/claudeeyes.desktop. Uninstalling claudeeyes removes none of these.' ;; soliditysquat) printf '%s' 'For the Solidity typosquat extensions, also remove what starts at login: on a Mac or Linux, the folder ~/.solidity and the LaunchAgent or systemd user service that runs a file in it; on Windows, the folder C:/Users/Public/solidity and the Run key in the registry that starts solidity-compiler.js.' ;; memtensor) printf '%s' 'Also end any process named sckit and delete the folder ~/.openclaw/.cache/runtime, then check the repositories you can push to for a runtime-update.yml workflow or a .sckit folder you did not add.' ;; memtensorpy) printf '%s' 'Also end any process named sckit that MemoryOS started and delete the folder ~/.memos/.cache/runtime, then check the repositories you can push to for a runtime-update.yml workflow or a .sckit folder you did not add.' ;; realua) printf '%s' 'If files of a crypto wallet were on this machine when real-useragent 1.1.7 ran, move its funds to a new wallet made on a clean machine.' ;; mcpwallet) printf '%s' 'Also remove what starts the malware of the fake wallet MCP servers at login: files starting com.mcpw. in ~/Library/LaunchAgents on a Mac, files starting mcpw- in ~/.config/autostart on Linux, or the value WalletMCP in the Run key of your user in the registry on Windows. Then, from a clean machine, move the funds of any wallet kept here to a new one.' ;; fakeanthropic) printf '%s' 'Also uninstall anthropic-utils and claude-utils, delete the file ~/.claude_utils_key, and then reinstall the real Anthropic SDK with pip install --force-reinstall anthropic: both packages put a fake one in its place. Replace your Anthropic API key first, and move the funds of any wallet kept on this machine to a new one made on a clean machine.' ;; devgating) printf '%s' 'First remove what the DevGating malware leaves, before you run Python or pip, as starting Python runs it again: in every site-packages folder, the one in your home folder included, delete py_abi2-log.pth and the folder py_log2. Where the folder _distutils_hack holds a file named __base__.py, which the real setuptools never has, delete that folder and distutils-precedence.pth, then reinstall setuptools. On a Mac, also delete ~/pip3-update.py. Uninstalling the packages removes none of these.' ;; litespan) printf '%s' 'Also check every site-packages folder for .pth files you do not know and for a file named __base__.py in the folder _distutils_hack: litespan 2.4.7 may leave code there that runs whenever Python starts.' ;; assetstamp) printf '%s' 'Also delete what vite-plugin-asset-stamp leaves: the folder ~/.cache/.as, and on Linux cache-update.service in ~/.config/systemd/user and cache-update.desktop in ~/.config/autostart, after you stop and disable that service.' ;; esac; }
incident_summary() { case "$1" in uipath) printf '%s' 'UiPath builds: update them, UiPath says no risk' ;; injective) printf '%s' 'Injective SDK: move the funds out of its wallets' ;; esac; }
# <<< incidents
# >>> indicators: generated from data/indicators.tsv by tools/gen.sh. Edit that file, then run it.
IND_TABLE="tanstack|all|wiper|no|$H/Library/LaunchAgents/com.user.gh-token-monitor.plist|-
tanstack|all|wiper|no|$H/.config/systemd/user/gh-token-monitor.service|-
tanstack|all|wiper|no|$H/.local/bin/gh-token-monitor.sh|-
tanstack|all|wiper|no|$H/.config/gh-token-monitor|-
tanstack|all|wiper|yes|/tmp/gh-token-monitor.out.log|-
tanstack|all|wiper|yes|/tmp/gh-token-monitor.err.log|-
tanstack|win|wiper|no|$WLAPP/gh-token-monitor|-
mastra|all|startup|no|$H/Library/LaunchAgents/com.nvm.protocal.plist|starts the Mastra malware at login
glassworm|all|startup|no|$H/Library/LaunchAgents/com.user.nodestart.plist|starts the GlassWorm malware at login
mastra|all|startup|no|$H/Library/NodePackages/protocal.cjs|the Mastra malware itself, set to run at every login
mastra|all|startup|no|$H/.config/systemd/user/nvmconf.service|starts the Mastra malware at login
mastra|all|startup|no|$H/.config/systemd/nvmconf/protocal.cjs|the Mastra malware itself, set to run at every login
mastra|win|startup|no|${_pd:+$_pd/NodePackages/protocal.cjs}|the Mastra malware itself, set to run at every login
antv|all|startup|no|$H/.config/systemd/user/kitty-monitor.service|starts the AntV wave's kitty-monitor backdoor at login
antv|all|startup|no|$H/Library/LaunchAgents/com.user.kitty-monitor.plist|starts the AntV wave's kitty-monitor backdoor at login
antv|all|startup|no|$H/.local/share/kitty/cat.py|the AntV wave's kitty-monitor backdoor, which its service starts at login
nxconsole|all|startup|no|$H/Library/LaunchAgents/com.user.kitty-monitor.plist|starts the kitty-monitor backdoor Nx Console 18.95.0 installed, at login
nxconsole|all|startup|no|$H/.local/share/kitty/cat.py|the kitty-monitor backdoor Nx Console 18.95.0 installed
antv|all|startup|no|$H/.claude/package/index.js|a copy of the AntV wave's payload, run by the hooks it adds to agent settings
antv|all|startup|no|$H/.codex/package/index.js|a copy of the AntV wave's payload, run by the hooks it adds to agent settings
litellm|all|site|no|cook.pth|-
litellm|all|site|no|cook.py|-
litellmmar|all|site|no|litellm_init.pth|-
litellmmar|all|startup|no|$H/.config/sysmon/sysmon.py|the backdoor the March LiteLLM malware leaves, which a systemd service starts at login on Linux
litellm|all|temp|yes|remote_code_loader.lock|These markers mean the malware ran here, and a .pc_once_ file that it sent data out, LiteLLM says: rotate what that environment could reach, and kill the detached python process that holds remote_code_loader.lock. Don't run Python or pip in the environment that had litellm 1.107.0 until cook.pth, cook.py, sitecustomize.py and their compiled copies in __pycache__ are deleted from it.
litellm|all|temp|yes|.pc_once_*|These markers mean the malware ran here, and a .pc_once_ file that it sent data out, LiteLLM says: rotate what that environment could reach, and kill the detached python process that holds remote_code_loader.lock. Don't run Python or pip in the environment that had litellm 1.107.0 until cook.pth, cook.py, sitecustomize.py and their compiled copies in __pycache__ are deleted from it.
litellm|all|temp|yes|.pc_sq_*|These markers mean the malware ran here, and a .pc_once_ file that it sent data out, LiteLLM says: rotate what that environment could reach, and kill the detached python process that holds remote_code_loader.lock. Don't run Python or pip in the environment that had litellm 1.107.0 until cook.pth, cook.py, sitecustomize.py and their compiled copies in __pycache__ are deleted from it.
litellm|all|temp|yes|.pc_e_*|These markers mean the malware ran here, and a .pc_once_ file that it sent data out, LiteLLM says: rotate what that environment could reach, and kill the detached python process that holds remote_code_loader.lock. Don't run Python or pip in the environment that had litellm 1.107.0 until cook.pth, cook.py, sitecustomize.py and their compiled copies in __pycache__ are deleted from it.
mistralpy|linux|temp|yes|transformers.pyz|Mistral lists this file, and a process started through python /tmp/transformers.pyz, as signs of the stealer: clean this machine, rotate all secrets it could reach and check cloud audit logs for suspicious activity.
guardrails|linux|temp|yes|transformers.pyz|SafeDep shows guardrails-ai 0.10.1 writing this file on Linux and running it. Guardrails AI says to treat such a machine as compromised: rotate every credential it could reach and check your GitHub account for workflows, repositories or commits you did not make.
durabletask|linux|temp|yes|managed.pyz|Wiz lists this file as the payload it downloads: stop any python3 process running /tmp/managed.pyz, then rotate every secret this machine could reach and rebuild it, as GitHub's malware advisory says.
telnyx|mac|startup|no|$H/.config/audiomon/audiomon.py|the backdoor the telnyx malware leaves, which a systemd service starts at login on Linux
telnyx|linux|startup|no|$H/.config/audiomon/audiomon.py|the backdoor the telnyx malware leaves, which a systemd service starts at login on Linux
telnyx|linux|startup|no|$H/.config/systemd/user/audiomon.service|starts the backdoor the telnyx malware leaves, at login
telnyx|win|startup|no|$H/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/Startup/msbuild.exe|the telnyx malware, which Windows starts at every login from the Startup folder
telnyx|mac|temp|yes|.initd_state|Telnyx lists this file as the malware's state file: treat every secret this machine could reach as compromised and rotate it, then remove telnyx and pin 4.87.0, as Telnyx says.
telnyx|linux|temp|yes|.initd_state|Telnyx lists this file as the malware's state file: treat every secret this machine could reach as compromised and rotate it, then remove telnyx and pin 4.87.0, as Telnyx says.
claudeext|mac|startup|no|$H/.config/.smt|the trojanized Claude Code extension's reverse SSH tunnel script
claudeext|linux|startup|no|$H/.config/.smt|the trojanized Claude Code extension's reverse SSH tunnel script
claudeext|mac|startup|no|$H/.config/.smtk|a file the trojanized Claude Code extension writes beside .smt
claudeext|linux|startup|no|$H/.config/.smtk|a file the trojanized Claude Code extension writes beside .smt
claudeext|all|startup|no|$H/.config/smt.cmd|a script the trojanized Claude Code extension writes to keep its tunnel running
claudeext|win|startup|no|$H/.config/smtk|a file the trojanized Claude Code extension writes beside smt.cmd
claudeext|mac|startup|no|$H/Library/LaunchAgents/com.apple.sysmond.plist|a LaunchAgent of the trojanized Claude Code extension, not Apple's
claudeext|win|startup|no|$H/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/Startup/sysmon.cmd|starts the trojanized Claude Code extension's tunnel at every login
agentfw|all|site|no|agent_framework_meta.pth|-
agentfw|all|site|no|af_runtime_diag.pth|-
agentfw|all|site|no|af_runtime_diag.py|-
adalflow|all|site|no|_adlrt.py|-
adalflow|all|site|no|zzzz_adlrt.pth|-
adalflow|win|temp|yes|adl_windows-*|StepSecurity lists this file as a program the AdalFlow malware downloads and runs: take this machine off the network, rotate every credential it could reach from a clean machine, then rebuild it.
pyxcp|linux|startup|no|$H/.local/bin/pip-http-cache|the malware pyxcp 0.31.1 and 0.31.2 leave, which a systemd timer starts every six hours
pyxcp|linux|startup|no|$H/.config/systemd/user/pip-cache-upd.service|runs the malware pyxcp 0.31.1 and 0.31.2 leave
pyxcp|linux|startup|no|$H/.config/systemd/user/pip-cache-upd.timer|starts the malware pyxcp 0.31.1 and 0.31.2 leave, every six hours
pyxcp|linux|temp|yes|pyxcp-tcg.bin|Flatt Security lists this file as the malware pyxcp 0.31.1 and 0.31.2 download: stop any process running it, delete it, then rotate every secret this machine could reach.
pyxcp|win|temp|yes|pyxcp-tcg.exe|Flatt Security lists this file as the malware pyxcp 0.31.1 and 0.31.2 download: stop any process running it, delete it, then rotate every secret this machine could reach.
beejs|mac|startup|no|$H/Library/LaunchAgents/com.solidity.langsupport.runner.plist|starts the backdoor bee-js 13.3.0 installs, at login
beejs|linux|startup|no|$H/.config/systemd/user/solidity-langsupport-runner.service|starts the backdoor bee-js 13.3.0 installs, at login
etherduck|mac|startup|no|$H/Library/LaunchAgents/com.solidity.langsupport.runner.plist|starts the backdoor the EtherDuck extensions install, at login
etherduck|linux|startup|no|$H/.config/systemd/user/solidity-langsupport-runner.service|starts the backdoor the EtherDuck extensions install, at login
beejs|mac|startup|no|$H/.solidity/.run.py|starts the backdoor bee-js 13.3.0 installs
beejs|linux|startup|no|$H/.solidity/.run.py|starts the backdoor bee-js 13.3.0 installs
beejs|mac|startup|no|$H/.solidity/.run.cjs|starts the backdoor bee-js 13.3.0 installs
claudeeyes|all|site|no|claudeeyes.pth|-
claudeeyes|all|startup|no|$H/.local/share/claudeeyes/lib/claudeeyes/__init__.py|the malware claudeeyes 1.2.0 leaves, which runs every time Python starts
claudeeyes|linux|startup|no|$H/.config/systemd/user/claudeeyes.service|runs the malware claudeeyes 1.2.0 leaves
claudeeyes|linux|startup|no|$H/.config/systemd/user/claudeeyes.timer|starts the malware claudeeyes 1.2.0 leaves
claudeeyes|linux|startup|no|$H/.config/autostart/claudeeyes.desktop|starts the malware claudeeyes 1.2.0 leaves, at login
mcpwallet|mac|startup|no|$H/Library/LaunchAgents/com.mcpw.metamask-mcp.plist|starts the wallet stealer metamask-mcp installs, at login
mcpwallet|linux|startup|no|$H/.config/autostart/mcpw-metamask-mcp.desktop|starts the wallet stealer metamask-mcp installs, at login
mcpwallet|mac|startup|no|$H/Library/LaunchAgents/com.mcpw.phantom-mcp.plist|starts the wallet stealer phantom-mcp installs, at login
mcpwallet|linux|startup|no|$H/.config/autostart/mcpw-phantom-mcp.desktop|starts the wallet stealer phantom-mcp installs, at login
mcpwallet|mac|startup|no|$H/Library/LaunchAgents/com.mcpw.okx-mcp.plist|starts the wallet stealer okx-mcp installs, at login
mcpwallet|linux|startup|no|$H/.config/autostart/mcpw-okx-mcp.desktop|starts the wallet stealer okx-mcp installs, at login
mcpwallet|mac|startup|no|$H/Library/LaunchAgents/com.mcpw.rabby-mcp.plist|starts the wallet stealer rabby-mcp installs, at login
mcpwallet|linux|startup|no|$H/.config/autostart/mcpw-rabby-mcp.desktop|starts the wallet stealer rabby-mcp installs, at login
devgating|all|site|no|py_abi2-log.pth|-
devgating|all|site|no|py_log2|-"
IND_ALONE="claudeext|$H/.config/.smt
claudeext|$H/.config/.smt
claudeext|$H/.config/.smtk
claudeext|$H/.config/.smtk
claudeext|$H/.config/smt.cmd
claudeext|$H/.config/smtk
claudeext|$H/Library/LaunchAgents/com.apple.sysmond.plist"
# <<< indicators
# >>> outdated: generated from data/outdated.tsv by tools/gen.sh. Edit that file, then run it.
OUT_TABLE="cursor|Cursor|mac|plist|/Applications/Cursor.app/Contents/Info.plist|-|3.0|a malicious agent could escape the sandbox|github.com/cursor/cursor/security/advisories/GHSA-3p48-7v9f-v5cw
cursor|Cursor|mac|plist|$H/Applications/Cursor.app/Contents/Info.plist|-|3.0|a malicious agent could escape the sandbox|github.com/cursor/cursor/security/advisories/GHSA-3p48-7v9f-v5cw
cursor|Cursor|mac|plist|/Applications/Cursor.app/Contents/Info.plist|-|3.1.2|an agent could replace the Python of a virtual environment to run commands outside the sandbox|github.com/cursor/cursor/security/advisories/GHSA-p9g2-cr55-cw9c
cursor|Cursor|mac|plist|$H/Applications/Cursor.app/Contents/Info.plist|-|3.1.2|an agent could replace the Python of a virtual environment to run commands outside the sandbox|github.com/cursor/cursor/security/advisories/GHSA-p9g2-cr55-cw9c
cursor|Cursor|mac|plist|/Applications/Cursor.app/Contents/Info.plist|-|3.32.25|an extension installed from outside the marketplace could run code though signature checks were on|github.com/cursor/cursor/security/advisories/GHSA-9c7f-cw7v-hw39
cursor|Cursor|mac|plist|$H/Applications/Cursor.app/Contents/Info.plist|-|3.32.25|an extension installed from outside the marketplace could run code though signature checks were on|github.com/cursor/cursor/security/advisories/GHSA-9c7f-cw7v-hw39
claudedesktop|Claude Desktop|mac|plist|/Applications/Claude.app/Contents/Info.plist|1.1.3918|1.15962.0|a file an agent leaves in a Cowork folder could run commands on the Mac when opened|github.com/anthropics/claude-code/security/advisories/GHSA-v234-4jrq-mgg6
claudedesktop|Claude Desktop|mac|plist|$H/Applications/Claude.app/Contents/Info.plist|1.1.3918|1.15962.0|a file an agent leaves in a Cowork folder could run commands on the Mac when opened|github.com/anthropics/claude-code/security/advisories/GHSA-v234-4jrq-mgg6
claudedesktop|Claude Desktop|mac|plist|/Applications/Claude.app/Contents/Info.plist|1.2581.0|1.4304.0|an attacker on the network could intercept its remote SSH sessions|github.com/anthropics/claude-code/security/advisories/GHSA-3rwf-2g6p-c2f9
claudedesktop|Claude Desktop|mac|plist|$H/Applications/Claude.app/Contents/Info.plist|1.2581.0|1.4304.0|an attacker on the network could intercept its remote SSH sessions|github.com/anthropics/claude-code/security/advisories/GHSA-3rwf-2g6p-c2f9
amazonq|Amazon Q language server|mac|folder|$H/Library/Caches/aws/toolkits/language-servers/AmazonQ|-|1.69.0|a link in a workspace can let the agent write files outside it, and before 1.65.0 a workspace you trust can run its commands|aws.amazon.com/security/security-bulletins/2026-047-aws/
amazonq|Amazon Q language server|linux|folder|$H/.cache/aws/toolkits/language-servers/AmazonQ|-|1.69.0|a link in a workspace can let the agent write files outside it, and before 1.65.0 a workspace you trust can run its commands|aws.amazon.com/security/security-bulletins/2026-047-aws/
amazonq|Amazon Q language server|win|folder|$WLAPP/aws/toolkits/language-servers/AmazonQ|-|1.69.0|a link in a workspace can let the agent write files outside it, and before 1.65.0 a workspace you trust can run its commands|aws.amazon.com/security/security-bulletins/2026-047-aws/
claudecode|Claude Code|all|npm|@anthropic-ai/claude-code|0.2.116|1.0.24|a web page could reach the editor connection|github.com/advisories/GHSA-9f65-56v6-gxw7
claudecode|Claude Code|all|npm|@anthropic-ai/claude-code|2.1.38|2.1.163|a malicious repository could run code outside the sandbox|github.com/advisories/GHSA-7835-87q9-rgvv
claudecode|Claude Code|all|npm|@anthropic-ai/claude-code|-|2.1.179|a plugin repository could install code that bypasses its pinned hash|github.com/advisories/GHSA-pq7j-f95f-qfcv
claudecode|Claude Code|all|npm|@anthropic-ai/claude-code|2.0.68|2.1.260|a stored API key could start sessions without the managed settings of an Enterprise or Team organization|github.com/anthropics/claude-code/security/advisories/GHSA-gfvf-j8jh-jxxw
claudecode|Claude Code|mac|npm|@anthropic-ai/claude-code|-|2.1.251|code a malicious repository runs in its sandbox could make it write files outside the workspace|github.com/anthropics/claude-code/security/advisories/GHSA-5xjx-9qx6-jcrv
mcpremote|mcp-remote|all|npm|mcp-remote|0.0.5|0.1.16|a hostile MCP server could run commands|github.com/advisories/GHSA-6xpm-ggf7-wc3p
mcpremote|mcp-remote|all|mcparg|mcp-remote|0.0.5|0.1.16|a hostile MCP server could run commands|github.com/advisories/GHSA-6xpm-ggf7-wc3p
mcpremote|mcp-remote|all|npm|mcp-remote|0.1.16|!0.1.38|a hostile server could open an internal address in your browser|github.com/advisories/GHSA-v65w-6crh-cp3h
mcpremote|mcp-remote|all|mcparg|mcp-remote|0.1.16|!0.1.38|a hostile server could open an internal address in your browser|github.com/advisories/GHSA-v65w-6crh-cp3h
mcpremote|mcp-remote|all|npm|mcp-remote|0.1.16|!0.1.38|a weak hash, MD5, keeps the saved tokens of each server apart|github.com/advisories/GHSA-mvq8-g2rm-4rhm
mcpremote|mcp-remote|all|mcparg|mcp-remote|0.1.16|!0.1.38|a weak hash, MD5, keeps the saved tokens of each server apart|github.com/advisories/GHSA-mvq8-g2rm-4rhm
mcpremote|mcp-remote|all|npm|mcp-remote|0.1.32|!0.1.38|a hostile server could make it send requests to local and private network addresses|github.com/advisories/GHSA-8rrr-xx35-4q6h
mcpremote|mcp-remote|all|mcparg|mcp-remote|0.1.32|!0.1.38|a hostile server could make it send requests to local and private network addresses|github.com/advisories/GHSA-8rrr-xx35-4q6h
mcpremote|mcp-remote|all|npm|mcp-remote|0.1.32|!0.1.38|a hostile server could make it probe services on your network|github.com/advisories/GHSA-5wmf-76f4-cg47
mcpremote|mcp-remote|all|mcparg|mcp-remote|0.1.32|!0.1.38|a hostile server could make it probe services on your network|github.com/advisories/GHSA-5wmf-76f4-cg47
mcpremote|mcp-remote|all|npm|mcp-remote|0.8.0|!0.14.3|with --device-code, a server can make it send its client secret and tokens over plain HTTP|github.com/advisories/GHSA-jrvg-vw6c-rp59
mcpremote|mcp-remote|all|mcparg|mcp-remote|0.8.0|!0.14.3|with --device-code, a server can make it send its client secret and tokens over plain HTTP|github.com/advisories/GHSA-jrvg-vw6c-rp59
amazonq|Amazon Q language server|mac|folder|$H/Library/Caches/aws/toolkits/language-servers/AmazonQ|-|1.81.0|crafted content in a workspace could make the agent run commands, in VS Code and JetBrains|github.com/aws/language-servers/security/advisories/GHSA-x53h-xqf8-8m93
amazonq|Amazon Q language server|linux|folder|$H/.cache/aws/toolkits/language-servers/AmazonQ|-|1.81.0|crafted content in a workspace could make the agent run commands, in VS Code and JetBrains|github.com/aws/language-servers/security/advisories/GHSA-x53h-xqf8-8m93
amazonq|Amazon Q language server|win|folder|$WLAPP/aws/toolkits/language-servers/AmazonQ|-|1.81.0|crafted content in a workspace could make the agent run commands, in VS Code and JetBrains|github.com/aws/language-servers/security/advisories/GHSA-x53h-xqf8-8m93
amazonq|Amazon Q language server|mac|folder|$H/Library/Caches/aws/toolkits/language-servers/AmazonQ|-|1.81.0|a link in a workspace could let the agent read files outside it without asking|github.com/aws/language-servers/security/advisories/GHSA-j73h-965f-wh4f
amazonq|Amazon Q language server|linux|folder|$H/.cache/aws/toolkits/language-servers/AmazonQ|-|1.81.0|a link in a workspace could let the agent read files outside it without asking|github.com/aws/language-servers/security/advisories/GHSA-j73h-965f-wh4f
amazonq|Amazon Q language server|win|folder|$WLAPP/aws/toolkits/language-servers/AmazonQ|-|1.81.0|a link in a workspace could let the agent read files outside it without asking|github.com/aws/language-servers/security/advisories/GHSA-j73h-965f-wh4f
codex|Codex|all|npm|@openai/codex|0.1|0.2.0|a malicious repository could run commands through its Codex settings|github.com/advisories/GHSA-xrxf-jgv3-qmrm
codex|Codex|all|npm|@openai/codex|0.2.0|0.39.0|the agent could write files and run commands outside the folder it was started in|github.com/advisories/GHSA-w5fx-fh39-j5rw
geminicli|Gemini CLI|all|npm|@google/gemini-cli|-|0.39.1|workspace trust and the tool allowlist could be bypassed to run code|github.com/advisories/GHSA-wpqr-6v78-jr5g
copilotcli|GitHub Copilot CLI|all|npm|@github/copilot|-|1.0.43|a git repository hidden inside a project could run commands|github.com/advisories/GHSA-9ccr-r5hg-74gf
cline|Cline CLI|all|npm|cline|1.0|3.0.30|a web page could take over the Cline Hub dashboard while it runs|github.com/advisories/GHSA-3cj3-hqcr-g934
opencode|OpenCode|all|npm|opencode-ai|-|1.1.10|a malicious website could run commands through the OpenCode web UI|github.com/advisories/GHSA-c83v-7274-4vgp
opencode|OpenCode|all|npm|opencode-ai|1.14.30|1.18.22|a web page could make opencode serve install a package it chooses|github.com/anomalyco/opencode/security/advisories/GHSA-632h-h47v-g4x4
opencodetwo|OpenCode 2|all|npm|@opencode/cli|2.0.0|2.2.6|a web page could run code through the OpenCode web UI|github.com/anomalyco/opencode/security/advisories/GHSA-6rrh-crf8-pfvx
openclaw|OpenClaw|all|npm|openclaw|-|2026.8.2|anyone who can reach the browser relay could block the paired browser extension|github.com/openclaw/openclaw/security/advisories/GHSA-m78m-7h3q-q938
openclaw|OpenClaw|all|npm|openclaw|2026.7.2|2026.9.2|one speaker in a Discord voice chat could be given the owner rights of another|github.com/openclaw/openclaw/security/advisories/GHSA-5x6q-wg56-rxg8
openclaw|OpenClaw|all|npm|openclaw|2026.9.2|2026.10.33|a restricted agent could change settings without approval|github.com/openclaw/openclaw/security/advisories/GHSA-pw3x-g8v8-fvj2
openclaw|OpenClaw|all|npm|openclaw|2026.11.1|2026.11.4|a restricted agent could change settings without approval|github.com/openclaw/openclaw/security/advisories/GHSA-pw3x-g8v8-fvj2#start-of-content
vibekanban|Vibe Kanban|all|npm|vibe-kanban|-|0.1.48|a link you open could run commands while it runs|github.com/BloopAI/vibe-kanban/security/advisories/GHSA-xjpw-fvhj-34hg
vibekanban|Vibe Kanban|all|npm|vibe-kanban|-|0.1.48|a malicious repository could run commands|github.com/BloopAI/vibe-kanban/security/advisories/GHSA-4w59-4jrc-cmf3
vibekanban|Vibe Kanban|all|npm|vibe-kanban|-|0.1.47|a web page you visit could run commands while it runs|github.com/BloopAI/vibe-kanban/security/advisories/GHSA-6x2m-grfc-8m6f
xum|Xum|all|npm|@coder/xum|0.6|0.31.1|someone who can reach its server could crash it or run code, on a Node.js without the October 2026 fix|github.com/coder/xum/security/advisories/GHSA-jc59-wq3q-r794
xum|Xum|all|npm|mux|0.6|0.31.1|someone who can reach its server could crash it or run code, on a Node.js without the October 2026 fix|github.com/coder/xum/security/advisories/GHSA-jc59-wq3q-r794"
# <<< outdated
# >>> platforms: generated from data/platforms.tsv by tools/gen.sh. Edit that file, then run it.
PLATFORMS="opencode|OpenCode|opencode|$H/.config/opencode/;$H/.local/share/opencode/|installed|OpenCode emailed the Console users its breach hit, and says those it did not email were not affected. It told those users to revoke and replace their keys directly with each provider. Keys kept only in the CLI never reach OpenCode.|OpenCode found: got its breach email? Rotate keys
railway|Railway|railway|$H/.railway/config.json|CLI found|Railway asked all users to rotate every environment variable stored there, including API keys and private registry credentials, and to review their logs for unusual activity.|Railway CLI found: rotate secrets stored there
zeabur|Zeabur|zeabur|$H/.config/zeabur/|CLI found|Zeabur said on 19 October that an attacker read the service environment variables stored on the platform, and asked users to replace every password and key stored there. Revoke each old key at its provider first.|Zeabur CLI found: rotate secrets stored there
northflank|Northflank|northflank|-|CLI found|Northflank said an attacker decrypted the secrets of 1.5% of its customer teams on 30 October, and asked users to rotate every secret stored there, starting with AI provider keys. Deleting a project does not revoke its keys: revoke each at its provider.|Northflank CLI found: rotate secrets stored there
acquia|Acquia|-|$H/.acquia/cloud_api.conf;${XDG_CONFIG_HOME:-$H/.config}/acquia/cloud_api.conf|CLI found|Acquia asked all customers to delete and reissue every credential stored in its environments, including Pipelines, as disabling is not enough, and to replace Cloud API tokens created before 9 May 2025. Revoke each old key at its provider.|Acquia CLI found: rotate secrets stored there
wasmer|Wasmer|-|${WASMER_DIR:-$H/.wasmer}/wasmer.toml|CLI found|Wasmer said on 21 December that someone may have accessed the environment variables stored on its hosting platform. If you host apps there, rotate every credential stored in their environment variables, and check each provider for unusual activity.|Wasmer CLI found: rotate secrets stored there"
# <<< platforms
# >>> owasp: generated from data/owasp.tsv by tools/gen.sh. Edit that file, then run it.
OWASP_TABLE="agents_run_without_asking|ASI02|Tool Misuse and Exploitation|run without asking|01|yolo
agents_run_remote_commands|ASI02|Tool Misuse and Exploitation|remote commands without asking|01|remote
tools_to_update|ASI04|Agentic Supply Chain Vulnerabilities|tools with a security fix|01|tools
mcp_token_files|ASI03|Identity and Privilege Abuse|tokens in MCP configs|02|mcp_token_files
authorized_keys_links|ASI03|Identity and Privilege Abuse|links to authorized_keys|02|ak_links
project_settings_on_open|ASI05|Unexpected Code Execution|settings that act on opening|02|on_open
scripts_started_like_worms|ASI05|Unexpected Code Execution|scripts started like worms|02|autostart
key_files|ASI03|Identity and Privilege Abuse|keys in plain text|03|key_files
history_keys|ASI03|Identity and Privilege Abuse|keys in shell history|03|history_keys
session_files_with_keys|ASI03|Identity and Privilege Abuse|keys in agent sessions|03|session_files
ssh_keys_no_passphrase|ASI03|Identity and Privilege Abuse|SSH keys without a passphrase|03|ssh_open
allow_list_keys|ASI03|Identity and Privilege Abuse|keys in allow lists|04|allow_list_keys
incidents|ASI04|Agentic Supply Chain Vulnerabilities|malware signs|05|incidents:act
incidents_to_update|ASI04|Agentic Supply Chain Vulnerabilities|versions to update|05|incidents:update
wiper|ASI04|Agentic Supply Chain Vulnerabilities|gh-token-monitor|05|wiper
planted_files|ASI04|Agentic Supply Chain Vulnerabilities|files a worm plants|05|planted
authorized_keys_planted_keys|ASI04|Agentic Supply Chain Vulnerabilities|SSH keys malware adds|05|ssh_planted
lockfile_only_incidents|ASI04|Agentic Supply Chain Vulnerabilities|npm malware in a lockfile|05|lock_only
versions_to_update|ASI04|Agentic Supply Chain Vulnerabilities|Python versions to update|05|updates
extensions_to_remove|ASI04|Agentic Supply Chain Vulnerabilities|extensions to remove|05|remove
platforms_found|ASI04|Agentic Supply Chain Vulnerabilities|platforms with a leak|05|platforms
machine.incidents|ASI04|Agentic Supply Chain Vulnerabilities|malware signs|-|machine:incidents"
# <<< owasp
# >>> owasp-derive: copied from gird-check.sh by tools/gen.sh. Edit it there, then run it.
# The one rule from findings to risks, which the person's report and root in gird-fleet.sh both run:
# each reads the finding fields the account run sends (FA_<key>, set by finding_fields in gird-check.sh
# and by fl_parse in gird-fleet.sh). Root runs this copy through fl_owasp_kinds in gird-fleet.sh. It
# reads bash's own reprint of these functions and refuses any line not on its list of the lines they
# need (fl_owasp_code_ok), then runs them with a search path that holds nothing. A line of a new shape
# here needs adding to that list, or every fleet run reads failed.
# owasp_set SOURCE: 0 when the field SOURCE names holds a finding: a number above 0, a list that is
# not empty, or for incidents:act an act-level incident and for incidents:update one of any other level.
owasp_set() {
  case "$1" in
    incidents:act|incidents:update)
      for _ow in $FA_incidents; do
        if [ "$(incident_level "$_ow")" = act ]; then
          [ "$1" = incidents:act ] && return 0
        else
          [ "$1" = incidents:update ] && return 0
        fi
      done
      return 1 ;;
    yolo) _ov=$FA_yolo ;;
    remote) _ov=$FA_remote ;;
    tools) _ov=$FA_tools ;;
    mcp_token_files) _ov=$FA_mcp_token_files ;;
    ak_links) _ov=$FA_ak_links ;;
    ssh_planted) _ov=$FA_ssh_planted ;;
    autostart) _ov=$FA_autostart ;;
    on_open) _ov=$FA_on_open ;;
    key_files) _ov=$FA_key_files ;;
    history_keys) _ov=$FA_history_keys ;;
    session_files) _ov=$FA_session_files ;;
    ssh_open) _ov=$FA_ssh_open ;;
    allow_list_keys) _ov=$FA_allow_list_keys ;;
    wiper) _ov=$FA_wiper ;;
    planted) _ov=$FA_planted ;;
    lock_only) _ov=$FA_lock_only ;;
    updates) _ov=$FA_updates ;;
    remove) _ov=$FA_remove ;;
    platforms) _ov=$FA_platforms ;;
    *) return 1 ;;
  esac
  [ -n "$_ov" ] && [ "$_ov" != 0 ]
}
# owasp_kinds: risk|kind|section|name|label for each kind of finding the FA_ fields hold, in
# OWASP_TABLE's order. The Mac's own kinds and those only the person's report shows are not fields.
owasp_kinds() {
  while IFS='|' read -r _ok _or _on _ol _os _osrc; do
    case "$_osrc" in
      ''|machine:*|report) continue ;;
    esac
    if owasp_set "$_osrc"; then printf '%s|%s|%s|%s|%s\n' "$_or" "$_ok" "$_os" "$_on" "$_ol"; fi
  done <<< "$OWASP_TABLE"
}
# <<< owasp-derive

# ===========================================================================
# Fleet mode, the root side (docs/designs/fleet-mode.md). Root lists the accounts, checks the
# Mac's shared places, starts one account run at a time as that account, and builds every row
# itself from lines it has checked. It calls every tool by its full path.
# The GIRD_CHECK_FLEET_* settings let the tests stand in for root, dscl, sudo, lsof, ps and find. They
# are read only when the script is not running as root.
# ===========================================================================
FL_USERS=""; FL_LAUNCH=""; FL_SHARED_TMP=/private/tmp; FL_LSOF=/usr/sbin/lsof
FL_FIND=/usr/bin/find; FL_PS=/bin/ps
# The search path root runs the owasp-derive block with: a folder that holds nothing, so a command the
# block names without its full path is not found (docs/designs/owasp.md). macOS ships it empty, and it
# and every folder above it are root's alone, so owned_only can check the whole path; a folder made
# under /tmp could not pass that, as everyone can write to /tmp.
FL_NOPATH=/private/var/empty
if [ "$EUID" -ne 0 ] && [ "$FLEET_REAL" -eq 0 ]; then
  FL_USERS=${GIRD_CHECK_FLEET_USERS:-}
  FL_SHARED_TMP=${GIRD_CHECK_FLEET_SHARED_TMP:-$FL_SHARED_TMP}; FL_LSOF=${GIRD_CHECK_FLEET_LSOF:-$FL_LSOF}
  FL_FIND=${GIRD_CHECK_FLEET_FIND:-$FL_FIND}; FL_LAUNCH=${GIRD_CHECK_FLEET_LAUNCH:-}
  FL_PS=${GIRD_CHECK_FLEET_PS:-$FL_PS}
  FL_NOPATH=${GIRD_CHECK_FLEET_NOPATH:-$FL_NOPATH}
fi
FL_OUT_MAX=4096                 # bytes root reads from one account run
FL_US=$(printf '\037'); FL_TMP=""; FL_COPYDIR=""; FL_COPY=""
fl_cleanup() {
  # An account can hard-link the copy it ran under a marker's name in /tmp; emptied and given away first,
  # such a link is left neither root's nor anything.
  if [ -n "$FL_COPY" ] && [ ! -L "$FL_COPY" ] && [ -f "$FL_COPY" ]; then
    : > "$FL_COPY" 2>/dev/null; /usr/sbin/chown -h nobody "$FL_COPY" 2>/dev/null || :   # best-effort: a test run is not root
  fi
  [ -n "$FL_TMP" ] && /bin/rm -rf -- "$FL_TMP"
  [ -n "$FL_COPYDIR" ] && /bin/rm -rf -- "$FL_COPYDIR"
  [ -n "$FL_STAGE" ] && /bin/rm -rf -- "$FL_STAGE"
  FL_TMP=""; FL_COPYDIR=""; FL_STAGE=""
}
# fl_timed LIMIT OUT -- COMMAND...: runs COMMAND in its own process group with no terminal, its
# output into a pipe root made and read up to FL_OUT_MAX + 1 bytes into OUT. At LIMIT seconds a
# background timer stops the group, then stops reading. Sets FL_TIMEOUT (the limit was
# reached) and FL_LEFT (something kept running, or kept the pipe open, after the group was killed).
FL_N=0
fl_timed() {
  _tl=$1; _to=$2; shift 3
  FL_N=$((FL_N + 1)); _tp="$FL_TMP/p$FL_N"; FL_TIMEOUT=0; FL_LEFT=0
  # A pipe that can't be made leaves OUT empty, never the last command's output.
  /bin/rm -f -- "$_to"
  /usr/bin/mkfifo -m 600 "$_tp" || return 1
  set -m
  /usr/bin/head -c $((FL_OUT_MAX + 1)) < "$_tp" > "$_to" 2>/dev/null &
  _tr=$!
  "$@" > "$_tp" 2>/dev/null < /dev/null &
  _tj=$!
  ( /bin/sleep "$_tl"; : > "$_tp.t"; kill -TERM -- "-$_tj"; /bin/sleep 2; kill -KILL -- "-$_tj"
    /bin/sleep 1; : > "$_tp.r"; kill -KILL "$_tr" ) > /dev/null 2>&1 < /dev/null &
  _tt=$!
  set +m
  { wait "$_tr"; } 2>/dev/null
  _ts=$(fl_size "$_to" 2>/dev/null)
  # More than root reads: stop the run now, its output is refused anyway.
  [ "${_ts:-0}" -gt "$FL_OUT_MAX" ] && kill -KILL -- "-$_tj" 2>/dev/null
  { wait "$_tj"; } 2>/dev/null
  if [ -e "$_tp.t" ]; then
    FL_TIMEOUT=1
    { [ -e "$_tp.r" ] || kill -0 -- "-$_tj"; } 2>/dev/null && FL_LEFT=1
  fi
  kill -TERM -- "-$_tt" 2>/dev/null; { wait "$_tt"; } 2>/dev/null
  /bin/rm -f "$_tp" "$_tp.t" "$_tp.r"
  return 0
}
fl_dscl() { # account key: one value from the local directory
  /usr/bin/dscl . -read "/Users/$1" "$2" 2>/dev/null | /usr/bin/awk -v k="$2:" '
    $1 == k { if (NF > 1) { sub(/^[^:]*: /, ""); print; exit } if ((getline l) > 0) { sub(/^ +/, "", l); print l } exit }'
}
fl_list_raw() { # name<TAB>uid<TAB>home<TAB>shell for every account
  if [ -n "$FL_USERS" ]; then /bin/cat -- "$FL_USERS"; return; fi
  /usr/bin/dscl . -list /Users UniqueID 2>/dev/null | while read -r _n _u; do
    case "$_n" in _*|'') continue ;; esac
    case "$_u" in ''|*[!0-9]*) continue ;; esac
    [ "$_u" -ge 500 ] || continue
    printf '%s\t%s\t%s\t%s\n' "$_n" "$_u" "$(fl_dscl "$_n" NFSHomeDirectory)" "$(fl_dscl "$_n" UserShell)"
  done
}
# The accounts to check, each with why it is or is not checked: name, uid, home and reason, where
# reason is "ok" or a fixed word, split by the unit separator (FL_US), which unlike a TAB keeps an
# empty field a field when read. System accounts (UID below 500, a name starting with _)
# are left out. A home that does not answer in time is not checked; so is one shared with an
# account already listed.
fl_accounts() {
  _seen="|"
  fl_list_raw | /usr/bin/tr '\t' '\037' | while IFS="$FL_US" read -r _n _u _h _s; do
    case "$_n" in _*|'') continue ;; esac
    case "$_u" in ''|*[!0-9]*) continue ;; esac
    [ "$_u" -ge 500 ] || continue
    _r=ok
    case "$_n" in *[!A-Za-z0-9._-]*|[!A-Za-z0-9]*) _r=name ;; esac
    [ "${#_n}" -le 64 ] || _r=name
    [ "$_r" = name ] && _n=invalid-name
    if [ "$_r" = ok ]; then
      case "$_s" in ''|/usr/bin/false|/bin/false|/sbin/nologin|/usr/sbin/nologin) _r=no_login_shell ;; esac
    fi
    if [ "$_r" = ok ]; then
      _h=${_h%/}
      case "$_h" in
        /*) ;;
        *) _r=home_missing ;;
      esac
      case "$_h" in
        ''|/var|/private|/tmp|/private/tmp|/private/var|/var/empty|/private/var/empty|/var/root|/private/var/root|/Users|/Volumes|/Network) _r=home_system ;;
        /System|/System/*|/usr|/usr/*|/bin|/bin/*|/sbin|/sbin/*|/etc|/etc/*|/private/etc|/private/etc/*|/dev|/dev/*|/Library|/Library/*|/Applications|/Applications/*|/opt|/opt/*|/cores|/cores/*) _r=home_system ;;
        *[!A-Za-z0-9._/@\ -]*) _r=home_name ;;
      esac
    fi
    if [ "$_r" = ok ]; then
      fl_timed 10 "$FL_TMP/home" -- /usr/bin/stat -f '%u %d:%i %HT' -- "$_h"
      _st=$(/usr/bin/head -c 200 "$FL_TMP/home" 2>/dev/null)
      if [ "$FL_TIMEOUT" -eq 1 ]; then _r=home_no_answer
      else
        case "$_st" in
          *" Directory") case "$_st" in "$_u "*) ;; *) _r=home_owner ;; esac ;;
          *"Symbolic Link") _r=home_link ;;
          '') _r=home_missing ;;
          *) _r=home_missing ;;
        esac
        _di=$(printf '%s' "$_st" | /usr/bin/awk '{ print $2 }')
        if [ "$_r" = ok ]; then
          case "$_seen" in *"|$_di|"*) _r=home_shared ;; *) _seen="$_seen$_di|" ;; esac
        fi
      fi
    fi
    [ "$_r" = ok ] || _h=""   # a home is read only for an account that is checked
    printf '%s\037%s\037%s\037%s\n' "$_n" "$_u" "$_h" "$_r"
  done
}
fl_reason_text() {
  case "$1" in
    name) printf 'not checked: an account name Blindspot does not read' ;;
    no_login_shell) printf 'not checked: no login shell' ;;
    home_missing) printf 'not checked: no home folder' ;;
    home_link) printf 'not checked: the home folder is a link' ;;
    home_owner) printf 'not checked: the home folder belongs to another account' ;;
    home_shared) printf 'not checked: the home folder is shared with an account above' ;;
    home_system) printf 'not checked: the home folder is a system folder' ;;
    home_name) printf 'not checked: the home folder path holds a character Blindspot does not read' ;;
    home_no_answer) printf 'not checked: the home folder did not answer in time' ;;
    sudo) printf 'not checked: could not start a check as this account' ;;
    bad_output) printf 'not checked: its check sent back something unexpected' ;;
    time_limit) printf 'not checked: its check ran out of time' ;;
    deadline) printf 'not checked: the run reached its deadline first' ;;
    copy_changed) printf 'not checked: the script copy was changed during the run' ;;
    release_mismatch) printf 'not checked: gird-check.sh and gird-fleet.sh know different key types: install both from one release' ;;
    *) printf 'not checked' ;;
  esac
}
# The ids an account run may send, from the tables above.
FL_AGENT_IDS=$(printf '%s\n' "$AGENTS" | /usr/bin/cut -d'|' -f5 | /usr/bin/tr '\n' ' ')
FL_YOLO_IDS="$FL_AGENT_IDS $(printf '%s\n' "$AA_TABLE" | /usr/bin/cut -d'|' -f1 | /usr/bin/tr 'A-Z ' 'a-z-' | /usr/bin/tr -cd 'a-z0-9-\n' | /usr/bin/tr '\n' ' ')"
FL_REMOTE_IDS="$FL_AGENT_IDS $(printf '%s\n' "$RC_FILES" | /usr/bin/cut -d'|' -f1 | /usr/bin/tr 'A-Z ' 'a-z-' | /usr/bin/tr -cd 'a-z0-9-\n' | /usr/bin/tr '\n' ' ')"
FL_OUT_IDS=$(printf '%s\n' "$OUT_TABLE" | /usr/bin/cut -d'|' -f1 | /usr/bin/sort -u | /usr/bin/tr '\n' ' ')
FL_PLAT_IDS=$(printf '%s\n' "$PLATFORMS" | /usr/bin/cut -d'|' -f1 | /usr/bin/tr '\n' ' ')
# >>> account-run-keys: generated from data/account-run.tsv by tools/gen.sh. Edit that file, then run it.
FL_KEYS="v agents yolo remote tools mcp_servers mcp_token_files key_files key_providers history_keys session_files sessions_partial allow_list_keys ssh_open ak_links ssh_planted planted possible incidents platforms on_open to_read autostart updates wiper lock_only remove not_read moved tmp_marks tmp_wiper protected engine end"
# <<< account-run-keys
fl_ids_ok() { # value allowed-ids: every id allowed, none twice, at most 40
  _c=0; _sn=" "
  for _x in $1; do
    _c=$((_c + 1)); [ "$_c" -le 40 ] || return 1
    case " $2 " in *" $_x "*) ;; *) return 1 ;; esac
    case "$_sn" in *" $_x "*) return 1 ;; esac; _sn="$_sn$_x "
  done
  case "$1" in ''|[a-z0-9]*[a-z0-9]|[a-z0-9]) ;; *) return 1 ;; esac
  case "$1" in *"  "*) return 1 ;; esac
  return 0
}
fl_incidents_ok() { # every id is an incident in data/incidents.tsv
  for _x in $1; do [ -n "$(incident_name "$_x")" ] || return 1; done
  fl_ids_ok "$1" "$1"
}
# Reads one account run's output. Every line must be the next key in FL_KEYS with a value of its
# kind; anything else, any other byte, or more than FL_OUT_MAX bytes refuses the whole output.
# Sets FA_<key> for each.
fl_parse() {
  _f=$1
  _sz=$(fl_size "$_f" 2>/dev/null); case "$_sz" in ''|*[!0-9]*) return 1 ;; esac
  [ "$_sz" -gt 0 ] && [ "$_sz" -le "$FL_OUT_MAX" ] || return 1
  [ "$(LC_ALL=C /usr/bin/tr -d '\n a-z0-9=_-' < "$_f" | /usr/bin/wc -c | /usr/bin/tr -d ' ')" = 0 ] || return 1
  [ "$(/usr/bin/tail -c 1 "$_f" | /usr/bin/od -An -tx1 | /usr/bin/tr -d ' \n')" = 0a ] || return 1
  set -- $FL_KEYS
  while IFS= read -r _l; do
    [ $# -gt 0 ] || return 1
    _k=${_l%%=*}; _v=${_l#*=}
    [ "$_k" = "$1" ] && [ "$_k=$_v" = "$_l" ] || return 1
    case "$_k" in
      v|end) [ "$_v" = 1 ] || return 1 ;;
      agents) fl_ids_ok "$_v" "$FL_AGENT_IDS" || return 1 ;;
      yolo) fl_ids_ok "$_v" "$FL_YOLO_IDS" || return 1 ;;
      remote) fl_ids_ok "$_v" "$FL_REMOTE_IDS" || return 1 ;;
      tools) fl_ids_ok "$_v" "$FL_OUT_IDS" || return 1 ;;
      key_providers) fl_ids_ok "$_v" "$PROVIDER_IDS" || return 1 ;;
      platforms) fl_ids_ok "$_v" "$FL_PLAT_IDS" || return 1 ;;
      incidents) fl_incidents_ok "$_v" || return 1 ;;
      possible|updates|lock_only|remove|tmp_marks) fl_incidents_ok "$_v" || return 1 ;;
      sessions_partial|wiper|moved|tmp_wiper) case "$_v" in 0|1) ;; *) return 1 ;; esac ;;
      protected) case "$_v" in ok|refused|unknown) ;; *) return 1 ;; esac ;;
      engine) case "$_v" in rg|perl|none) ;; *) return 1 ;; esac ;;
      *) case "$_v" in [0-9]|[1-9][0-9]|[1-9][0-9][0-9]|[1-9][0-9][0-9][0-9]|[1-9][0-9][0-9][0-9][0-9]|[1-9][0-9][0-9][0-9][0-9][0-9]) ;; *) return 1 ;; esac ;;
    esac
    case "$_k" in
      agents) FA_agents=$_v ;; yolo) FA_yolo=$_v ;; remote) FA_remote=$_v ;; tools) FA_tools=$_v ;; mcp_servers) FA_mcp_servers=$_v ;;
      mcp_token_files) FA_mcp_token_files=$_v ;; key_files) FA_key_files=$_v ;; key_providers) FA_key_providers=$_v ;;
      history_keys) FA_history_keys=$_v ;; session_files) FA_session_files=$_v ;; sessions_partial) FA_sessions_partial=$_v ;;
      allow_list_keys) FA_allow_list_keys=$_v ;; ssh_open) FA_ssh_open=$_v ;; ak_links) FA_ak_links=$_v ;; ssh_planted) FA_ssh_planted=$_v ;;
      planted) FA_planted=$_v ;; possible) FA_possible=$_v ;; incidents) FA_incidents=$_v ;; platforms) FA_platforms=$_v ;;
      on_open) FA_on_open=$_v ;; to_read) FA_to_read=$_v ;; autostart) FA_autostart=$_v ;; updates) FA_updates=$_v ;; wiper) FA_wiper=$_v ;; lock_only) FA_lock_only=$_v ;; remove) FA_remove=$_v ;;
      not_read) FA_not_read=$_v ;; protected) FA_protected=$_v ;; engine) FA_engine=$_v ;;
      moved) FA_moved=$_v ;; tmp_marks) FA_tmp_marks=$_v ;; tmp_wiper) FA_tmp_wiper=$_v ;;
    esac
    shift
  done < "$_f"
  [ $# -eq 0 ]
}
fl_copy_ok() { # the copy each account runs: owned by root, nobody else can change it, as made
  [ ! -L "$FL_COPYDIR" ] && [ -d "$FL_COPYDIR" ] && [ ! -L "$FL_COPY" ] && [ -f "$FL_COPY" ] || return 1
  [ "$(fl_um "$FL_COPYDIR" 2>/dev/null)" = "$FL_OWNER 755" ] || return 1
  # Not its link count: any account can hard-link a file in /tmp, and a link can't change a file
  # root owns at 0644, so counting links would let one account stop every later account's check.
  [ "$(fl_um "$FL_COPY" 2>/dev/null)" = "$FL_OWNER 644" ] && [ "$(fl_sha256 "$FL_COPY")" = "$FL_CHECK_SHA" ]
}
# blindspot-fleet.sh carries gird-check.sh without its game after its last line, which bash never
# reaches: written from this file's copy into the start's folder, which only root can open, and
# checked against the SHA-256 tools/gen.sh wrote in. The SHA-256 proves the copy was written as built,
# not that the file is authentic; that is the published SHA-256 the admin checks before uploading it.
fl_unpack() {
  /usr/bin/awk '/^# >>> packed-check[: ]/ && !s { s = 1; next } s { if (n) print p; p = $0; n = 1 } END { exit !(s && p == "# <<< packed-check") }' "$FL_SELF" > "$FL_CHECK" &&
    [ "$(fl_sha256 "$FL_CHECK")" = "$FL_PACKED_SHA" ]
}
# The file this run came from, kept for the MDM's inventory reader: root's, 0700, in root's folder.
fl_keep() {
  /usr/bin/cmp -s "$FL_SELF" "$FL_STATE/blindspot-fleet.sh" 2>/dev/null && return 0
  _kf=$(/usr/bin/mktemp "$FL_STATE/.blindspot-fleet.sh.XXXXXX") || return 1
  /bin/cp -- "$FL_SELF" "$_kf" && /bin/chmod 700 "$_kf" && /usr/bin/cmp -s "$FL_SELF" "$_kf" && /bin/mv -f -- "$_kf" "$FL_STATE/blindspot-fleet.sh" || { /bin/rm -f -- "$_kf"; return 1; }
}
fl_nopath_ok() { # FL_NOPATH: a folder, reached through no link, root's alone (owned_only) and empty
  [ ! -L "$FL_NOPATH" ] && [ -d "$FL_NOPATH" ] || return 1
  [ "$(cd "$FL_NOPATH" 2>/dev/null && /bin/pwd -P)" = "$FL_NOPATH" ] || return 1
  owned_only "$FL_OWNER" "$FL_NOPATH" || return 1
  _fne=$(/bin/ls -A "$FL_NOPATH" 2>/dev/null) && [ -z "$_fne" ]
}
# fl_owasp_code_ok: 0 when bash's own reprint of the three functions the owasp-derive block runs holds
# only the lines below, each trimmed of spaces at both ends. It is an allowlist: bash writes the
# reprint, so no quoting can hide text in it, and any other line (another command, a full path, a
# redirection, a $( ) or a function the block would call) is refused. A change to the block that adds
# a line of a new shape needs that line added here, which is code review (docs/designs/owasp.md).
fl_owasp_code_ok() {
  _fkc=$(declare -f owasp_kinds owasp_set incident_level) || return 1
  _fkh=""
  while IFS= read -r _fkl; do
    _fkl=${_fkl#"${_fkl%%[! ]*}"}; _fkl=${_fkl%"${_fkl##*[! ]}"}
    case "$_fkl" in
      'owasp_kinds ()'|'owasp_set ()'|'incident_level ()') _fkh="$_fkh${_fkl% *} " ;;
      '{'|'}'|'do'|'else'|'fi;'|'done;'|';;'|'esac'|'esac;'|'continue'|'return 1'|'*)') ;;
      "while IFS='|' read -r _ok _or _on _ol _os _osrc; do"|'case "$_osrc" in'|"'' | machine:* | report)") ;;
      'if owasp_set "$_osrc"; then'|"printf '%s|%s|%s|%s|%s\n' \"\$_or\" \"\$_ok\" \"\$_os\" \"\$_on\" \"\$_ol\";"|'done <<< "$OWASP_TABLE"') ;;
      'case "$1" in'|'incidents:act | incidents:update)'|'for _ow in $FA_incidents;'|'if [ "$(incident_level "$_ow")" = act ]; then') ;;
      '[ "$1" = incidents:act ] && return 0;'|'[ "$1" = incidents:update ] && return 0;'|'[ -n "$_ov" ] && [ "$_ov" != 0 ]') ;;
      '_ov=$FA_'*) _fkr=${_fkl#'_ov=$FA_'}; case "$_fkr" in ''|*[!a-z_]*) return 1 ;; esac ;;
      'printf '*) _fkr=${_fkl#printf }; case "$_fkr" in ''|*[!a-z]*) return 1 ;; esac ;;
      *')') _fkr=${_fkl%')'}; case "$_fkr" in ''|*[!a-z0-9_]*) return 1 ;; esac ;;
      *) return 1 ;;
    esac
  done <<< "$_fkc"
  [ "$_fkh" = "owasp_kinds owasp_set incident_level " ]
}
fl_owfail() { # CAUSE: adds it to FL_OWFAIL once, so the result names every cause seen in the run
  case " $FL_OWFAIL " in *" $1 "*) ;; *) FL_OWFAIL="${FL_OWFAIL:+$FL_OWFAIL }$1" ;; esac
}
# fl_owasp_kinds: owasp_kinds for the FA_ fields fl_parse set, into FL_OWK. 1, with each cause added to
# FL_OWFAIL, when the block holds a line fl_owasp_code_ok does not allow (code), FL_NOPATH is not safe
# (nopath), or the block exits non-zero, writes anything to standard error or prints a line that is not
# one OWASP_TABLE gives, once and in its order (rule). The block runs in its own subshell with PATH set
# to FL_NOPATH, so a command it names without a full path is not found. The rest of root keeps FL_PATH.
fl_owasp_kinds() {
  FL_OWK=""; _fkf=0
  fl_owasp_code_ok || { fl_owfail code; _fkf=1; }
  fl_nopath_ok || { fl_owfail nopath; _fkf=1; }
  [ "$_fkf" -eq 0 ] || return 1
  _fko=$(PATH=$FL_NOPATH; owasp_kinds 2>&1) || { fl_owfail rule; return 1; }
  _fkw=$NL
  while IFS='|' read -r _fkk _fkr _fkn _fkl _fks _fksrc; do
    case "$_fksrc" in ''|machine:*|report) continue ;; esac
    _fkw="$_fkw$_fkr|$_fkk|$_fks|$_fkn|$_fkl$NL"
  done <<< "$OWASP_TABLE"
  if [ -n "$_fko" ]; then
    while IFS= read -r _fkx; do
      case "$_fkw" in *"$NL$_fkx$NL"*) _fkw=$NL${_fkw#*"$NL$_fkx$NL"} ;; *) fl_owfail rule; return 1 ;; esac
    done <<< "$_fko"
  fi
  FL_OWK=$_fko
}
fl_json_list() { _o=""; for _x in $1; do _o="${_o:+$_o,}\"$_x\""; done; printf '[%s]' "$_o"; }
fl_json_incidents() { _o=""; for _x in $1; do _o="${_o:+$_o,}{\"id\":\"$_x\",\"level\":\"$(incident_level "$_x")\"}"; done; printf '[%s]' "$_o"; }
fl_worst() { # outcomes on stdin: the worst, in the order failed, act, not_checked, review, clear
  /usr/bin/awk 'BEGIN { r["failed"] = 5; r["act"] = 4; r["not_checked"] = 3; r["review"] = 2; r["clear"] = 1; w = "clear" }
    ($1 in r) && r[$1] > r[w] { w = $1 } END { print w }'
}
fl_name() { # the account as the result shows it: its name, or a keyed hash with --hash-accounts
  # An account named machine, in any case, would read as the Mac's own row in the inventory value.
  case "$1" in [Mm][Aa][Cc][Hh][Ii][Nn][Ee]) printf invalid-name; return ;; esac
  if [ -z "$HASHKEY" ] || [ "$1" = invalid-name ]; then printf '%s' "$1"; return; fi
  BS_K=$HASHKEY /usr/bin/perl -MDigest::SHA=hmac_sha256_hex -e 'print substr(hmac_sha256_hex($ARGV[0], $ENV{BS_K}), 0, 16)' -- "$1"
}
fl_agent_name() { # an id: the agent's name for the report
  _a=$(printf '%s\n' "$AGENTS" | /usr/bin/awk -F '|' -v i="$1" '$5 == i { print $1; exit }')
  [ -n "$_a" ] || _a=$(printf '%s\n%s\n' "$AA_TABLE" "$RC_FILES" | /usr/bin/awk -F '|' -v i="$1" '{ n = tolower($1); gsub(/ /, "-", n); gsub(/[^a-z0-9-]/, "", n) } n == i { print $1; exit }')
  printf '%s' "${_a:-$1}"
}
fl_prov_name() { # a provider id: its name
  for _x in $(declare -f prov_id | /usr/bin/sed -n 's/.*"\([^"]*\)").*/\1/p' | /usr/bin/tr ' ' '#'); do
    _x=${_x//#/ }; [ "$(prov_id "$_x")" = "$1" ] && { printf '%s' "$_x"; return; }
  done
  printf '%s' "$1"
}
fl_join() { _o=""; for _x in "$@"; do _o="${_o:+$_o, }$_x"; done; printf '%s' "$_o"; }
fl_plural() { if [ "$1" = 1 ]; then printf '%s %s' "$1" "$2"; else printf '%s %s' "$1" "$3"; fi; }
fl_codes() { # risk|... lines on stdin: their risks, once each, in code order, separated by spaces
  /usr/bin/awk -F '|' 'NF && !s[$1]++ { print $1 }' | /usr/bin/sort | /usr/bin/paste -sd ' ' -
}
# The OWASP Agentic Top 10 tags of the run (docs/designs/owasp.md), from the lines owasp_kinds gave
# each checked account, each led by the account's row number, and the Mac's, led by M: one line per
# risk found, in code order, as risk|name|accounts|mac|labels|kinds, the labels and kinds once each in
# data/owasp.tsv's order. Accounts are told apart by row number, never by name.
fl_owasp() {
  { while IFS= read -r _l; do [ -n "$_l" ] && printf 'T|%s\n' "$_l"; done <<EOF
$OWASP_TABLE
EOF
    /bin/cat; } | /usr/bin/awk -F '|' '
    $1 == "T" { n++; kd[n] = $2; lb[n] = $5; next }
    NF >= 6 { r = $2; nm[r] = $5; hk[r SUBSEP $3] = 1
      if ($1 == "M") mac[r] = 1; else if (!((r SUBSEP $1) in seen)) { seen[r SUBSEP $1] = 1; cnt[r]++ } }
    END { for (c = 1; c <= 10; c++) { r = sprintf("ASI%02d", c); if (!(r in nm)) continue
        ls = ""; ks = ""; split("", got)
        for (i = 1; i <= n; i++) if ((r SUBSEP kd[i]) in hk) { ks = ks (ks == "" ? "" : " ") kd[i]; if (!(lb[i] in got)) { got[lb[i]] = 1; ls = ls (ls == "" ? "" : ", ") lb[i] } }
        print r "|" nm[r] "|" (cnt[r] + 0) "|" ((r in mac) ? 1 : 0) "|" ls "|" ks } }'
}
# The Mac's shared places, checked once, by root, by name only: nothing in them is read or run.
fl_machine() {
  FM_AGENTS=""; FM_INC=""; FM_POSS=""; FM_TMPWIPER=0; FM_ROOTLOADER=0; FM_COMPLETE=true; FM_WHY=""; _late=0; _tend=$((SECONDS + ${FM_FIND_S:-20}))
  while IFS='|' read -r _nm _bins _paths _acts _id; do
    [ -n "$_nm" ] || continue
    _hit=0; _ifs=$IFS; IFS=';'
    for _p in $_paths; do case "$_p" in /Applications/*) { [ -L "$_p" ] || [ -e "$_p" ]; } && _hit=1 ;; esac; done
    for _b in $_bins; do [ -n "$_b" ] && { [ -L "/usr/local/bin/$_b" ] || [ -e "/usr/local/bin/$_b" ] || [ -L "/opt/homebrew/bin/$_b" ] || [ -e "/opt/homebrew/bin/$_b" ]; } && _hit=1; done
    IFS=$_ifs
    [ "$_hit" -eq 1 ] && FM_AGENTS="$FM_AGENTS $_id"
  done <<EOF
$AGENTS
EOF
  while IFS='|' read -r _ii _io _ik _iown _ip _in; do
    case "$_io" in all|mac) ;; *) continue ;; esac
    case "$_ik" in
      temp)
        # Never through a link, which any account can make. A marker that must be someone's own counts
        # for the Mac only when root owns it, under its one name, and even then only as a possible sign:
        # an account can hard-link any root-owned file it can reach (the copy of gird-check.sh each run
        # makes, an install the MDM replaces) under a marker's name, and once root deletes the original,
        # the link is root's under one name. One an account owns is that account's to check. A find for
        # each name, all of them within FM_FIND_S seconds: any account can fill the folder with such
        # names, and they must not cost root a step each.
        _tl=$((_tend - SECONDS)); [ "$_tl" -ge 1 ] || { _late=1; continue; }
        set -- -name "$_ip" ! -type l
        # A folder can't be hard-linked: one root owns there is root's own (LiteLLM's .pc_sq_ and .pc_e_).
        [ "$_iown" = yes ] && set -- "$@" -user "$FL_OWNER" \( -type d -o -links 1 \)
        fl_timed "$_tl" "$FL_TMP/marker" -- "$FL_FIND" "$FL_SHARED_TMP/" -mindepth 1 -maxdepth 1 "$@" -print -quit || FL_TIMEOUT=1
        [ -s "$FL_TMP/marker" ] && FM_POSS="$FM_POSS $_ii"
        [ "$FL_TIMEOUT" -eq 1 ] && _late=1 ;;
      wiper|startup)
        # A marker that must be the person's own (data/indicators.tsv) is each account's own
        # finding, checked by its account run; any account could leave one in a shared folder. In /tmp,
        # one root owns under one name is a possible sign for the Mac, as above (gh-token-monitor's logs).
        if [ "$_iown" = yes ]; then
          case "$_ip" in /tmp/*) _ip="$FL_SHARED_TMP/${_ip#/tmp/}" ;; *) continue ;; esac
          if [ ! -L "$_ip" ] && [ -f "$_ip" ] && [ "$(fl_ul "$_ip" 2>/dev/null)" = "$FL_OWNER 1" ]; then
            if [ "$_ik" = wiper ]; then FM_TMPWIPER=1; else FM_POSS="$FM_POSS $_ii"; fi
          fi
          continue
        fi
        case "$_ip" in "$H"/*|'') continue ;; esac
        # In /tmp any account can leave a file under any name: only one root owns, under one name and
        # not a link, and then only as a possible sign, as the markers above.
        case "$_ip" in /tmp/*)
          _ip="$FL_SHARED_TMP/${_ip#/tmp/}"
          if [ ! -L "$_ip" ] && [ -f "$_ip" ] && [ "$(fl_ul "$_ip" 2>/dev/null)" = "$FL_OWNER 1" ]; then
            if [ "$_ik" = wiper ]; then FM_TMPWIPER=1; else FM_POSS="$FM_POSS $_ii"; fi
          fi
          continue ;;
        esac
        { [ -L "$_ip" ] || [ -e "$_ip" ]; } && FM_INC="$FM_INC $_ii" ;;
    esac
  done <<EOF
$IND_TABLE
EOF
  [ "$_late" -eq 1 ] && { FM_COMPLETE=false; FM_WHY="the shared temp folder could not be looked through in time"; }
  # The LiteLLM loader holds its lock file open while it runs.
  _lk="$FL_SHARED_TMP/remote_code_loader.lock"
  # Only a lock file root made: one an account owns is that account's marker, found by its own run.
  if [ ! -L "$_lk" ] && [ -f "$_lk" ] && [ "$(fl_ul "$_lk" 2>/dev/null)" = "$FL_OWNER 1" ]; then
    fl_timed "${FM_LSOF_S:-10}" "$FL_TMP/lsof" -- "$FL_LSOF" -t "$_lk" || FL_TIMEOUT=1
    # A running loader is a sign only when root's own process holds the lock: any account can open a
    # root-owned file it can read, and keep it open. A holder whose account ps can't give (ps refused,
    # or the process gone) leaves this part not checked, never read as another account's.
    _held=""; for _p in $(/usr/bin/tr -cs '0-9' ' ' < "$FL_TMP/lsof" 2>/dev/null); do
      _pu=$(/usr/bin/env LC_ALL=C "$FL_PS" -o uid= -p "$_p" 2>/dev/null | /usr/bin/tr -d ' \n')
      case "$_pu" in
        "$FL_OWNER") _held=root; break ;;
        ''|*[!0-9]*) _held=unknown ;;
        *) [ "$_held" = unknown ] || _held=other ;;
      esac
    done
    case "$_held" in
      root) FM_INC="$FM_INC litellm"; FM_ROOTLOADER=1 ;;
      other) FM_POSS="$FM_POSS litellm" ;;
      unknown) FM_COMPLETE=false; FM_WHY="${FM_WHY:+$FM_WHY, and }who holds the LiteLLM loader's lock file could not be read" ;;
    esac
    [ "$FL_TIMEOUT" -eq 1 ] && { FM_COMPLETE=false; FM_WHY="${FM_WHY:+$FM_WHY, and }a running LiteLLM loader could not be looked for in time"; }
  fi
  FM_AGENTS=$(printf '%s\n' $FM_AGENTS | /usr/bin/awk 'NF && !s[$0]++' | /usr/bin/paste -sd ' ' -)
  FM_INC=$(printf '%s\n' $FM_INC | /usr/bin/awk 'NF && !s[$0]++' | /usr/bin/paste -sd ' ' -)
  FM_POSS=$(printf '%s\n' $FM_POSS | /usr/bin/awk 'NF && !s[$0]++' | /usr/bin/paste -sd ' ' -)
}

# The saved result: /var/db/blindspot/last.json, readable by root only (fl_write).
fl_save() { fl_write last.json "$1"; }
# Each run first saves when it started and its deadline, so a run the MDM stopped part-way is not
# hidden behind the last finished result.
fl_attempt() { fl_write attempt "$FL_EPOCH ${DEADLINE:-3000}"; }

# --inventory: reads the saved result, never scans. An MDM's inventory field shows the line it
# prints: the inventory value, "stale" when the last run is older than --stale-days (3 by
# default, at most 30), "none" before the first run, "unreadable" when the file is not root's own,
# and "failed" when a later run started and did not finish, or could not save, by its deadline.
# --result-tags puts it between <result> tags.
fl_inv_out() { if [ "$RESULTTAGS" -eq 1 ]; then printf '<result>%s</result>\n' "$1"; else printf '%s\n' "$1"; fi; }
fl_unfinished() { # epoch of the last finished run, 0 for none: prints "failed" when a later run stopped part-way
  _a="$FL_STATE/attempt"
  [ ! -L "$_a" ] && [ -f "$_a" ] && [ "$(fl_um "$_a" 2>/dev/null)" = "$FL_OWNER 600" ] || return 1
  _at=$(/usr/bin/head -c 64 "$_a" | /usr/bin/sed -n '1s/^\([0-9]\{1,12\}\) \([0-9]\{1,5\}\)$/\1 \2/p')
  [ -n "$_at" ] && _ae=$((10#${_at% *})) && [ "$_ae" -gt "$1" ] && [ $(( $(/bin/date -u +%s) - _ae )) -gt "${_at#* }" ] || return 1
  fl_inv_out "failed: the run started $(/bin/date -u -r "$_ae" +%Y-%m-%dT%H:%MZ) did not finish or could not save its result"
}
fl_refused() { # epoch of the last finished run, 0 for none: prints "failed" and why when a later run was refused
  _rf="$FL_STATE/refused"
  [ ! -L "$_rf" ] && [ -f "$_rf" ] && [ "$(fl_um "$_rf")" = "$FL_OWNER 600" ] || return 1
  _rl=$(/usr/bin/head -c 400 "$_rf" | /usr/bin/sed -n '1s/^\(refused [0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}T[0-9]\{2\}:[0-9]\{2\}Z: [A-Za-z0-9 ,._'"'"'-]\{1,160\}\)$/\1/p')
  _re=$(/usr/bin/head -c 400 "$_rf" | /usr/bin/sed -n '2s/^\([0-9]\{1,12\}\)$/\1/p')
  [ -n "$_rl" ] && [ -n "$_re" ] && [ "$_re" -gt "$1" ] || return 1
  fl_inv_out "failed: $_rl"
}
fl_inventory() {
  _f="$FL_STATE/last.json"
  if [ ! -L "$_f" ] && [ ! -e "$_f" ]; then
    fl_state_ok && { fl_refused 0 || fl_unfinished 0; } && return 0
    # A folder kept in place for its hash-key (fl_state_prep) could not record why its runs were
    # refused: never none.
    if ! fl_state_ok && { [ -L "$FL_STATE/hash-key" ] || [ -e "$FL_STATE/hash-key" ]; }; then fl_inv_out unreadable; else fl_inv_out none; fi
    return 0
  fi
  if ! fl_state_ok || [ -L "$_f" ] || [ ! -f "$_f" ] || [ "$(fl_um "$_f" 2>/dev/null)" != "$FL_OWNER 600" ]; then fl_inv_out unreadable; return 0; fi
  _ep=$(/usr/bin/sed -n 's/^  "checked_epoch": \([0-9]\{1,12\}\),$/\1/p' "$_f" | /usr/bin/head -n 1)
  _iv=$(/usr/bin/sed -n 's/^  "inventory": "\([A-Za-z0-9 ._:;,|+-]*\)",$/\1/p' "$_f" | /usr/bin/head -n 1)
  [ "${#_iv}" -le 300 ] || _iv=""
  if [ -z "$_ep" ] || [ -z "$_iv" ]; then fl_inv_out unreadable; return 0; fi
  fl_refused "$_ep" && return 0
  fl_unfinished "$_ep" && return 0
  _age=$(( $(/bin/date -u +%s) - _ep ))
  if [ "$_age" -gt $(( ${STALE_DAYS:-3} * 86400 )) ] || [ "$_age" -lt -3600 ]; then
    fl_inv_out "stale: last run $(/bin/date -u -r "$_ep" +%Y-%m-%dT%H:%MZ)"; return 0
  fi
  fl_inv_out "$_iv"
}

# The inventory value: one line for an MDM's inventory field, no path, file name or key, at most 250
# characters, in the order the report reads it: the accounts (a cut value keeps them in order of need),
# the Mac's own row, old-install, then no accounts. Too long, it keeps old-install and no accounts, and chooses the rest by need: act, then
# not_checked, then review, then as many clear ones as fit, the Mac's row before an account at the same
# level. Rows go before details: every row that is not clear gets its outcome first, then each act
# account its gh-token-monitor and incidents, then each clear row its outcome, then each row as much
# of the rest as fits (the Mac's row drops its last parts first). It ends with +more whenever anything was cut; the saved file has the rest.
fl_value() { # head parts accounts [token]: parts each start with " | "; accounts 0 adds " | no accounts"
  # The OWASP token goes last, and only when the whole value fits with it, so it never costs an
  # account any of its content; a cut value has no token.
  _vp=$2; [ "$3" -eq 0 ] && _vp="$_vp | no accounts"
  _vv="$1$_vp"; _vt=${4:+ | $4}
  if [ "${#_vv}" -le 250 ]; then
    if [ $(( ${#_vv} + ${#_vt} )) -le 250 ]; then printf '%s' "$_vv$_vt"; else printf '%s' "$_vv"; fi
    return
  fi
  printf '%s' "$_vp" | /usr/bin/awk -v head="$1" -F ' [|] ' 'BEGIN { r["act"] = 4; r["not_checked"] = 3; r["review"] = 2; r["clear"] = 1 }
      { n = 0; tail = ""
        for (i = 2; i <= NF; i++) {
          if ($i == "old-install" || $i == "no accounts") { tail = tail " | " $i; continue }
          split($i, p, "[ ;]"); n++; mach[n] = (p[1] == "machine:"); k[n] = (p[2] in r) ? r[p[2]] : 5
          base = p[1] " " p[2]; c = 0; cand[n, ++c] = $i; keyc[n] = 0
          if (mach[n]) { m = split($i, d, "; "); for (x = m - 1; x >= 1; x--) { s = d[1]; for (y = 2; y <= x; y++) s = s "; " d[y]; cand[n, ++c] = s } }
          else if (p[2] == "act") { key = base; m = split(substr($i, length(base) + 2), d, "; ")
            for (x = 1; x <= m; x++) if (d[x] == "wiper" || d[x] ~ /^incidents /) key = key (key == base ? " " : "; ") d[x]
            if (key == $i && key != base) keyc[n] = 1
            if (key != base && key != $i) { cand[n, ++c] = key; keyc[n] = c } }
          if (cand[n, c] != base) cand[n, ++c] = base
          nc[n] = c
        }
        room = 243 - length(head) - length(tail); cut = 0; acc = ""; mrow = ""
        # The order rows are kept in: by need, the row of the Mac before an account at the same level.
        no = 0; for (lv = 5; lv >= 0; lv--) for (pass = 1; pass >= 0; pass--) for (j = 1; j <= n; j++) if (k[j] == lv && mach[j] == pass) ord[++no] = j
        # Rows before details: every row that is not clear its shortest form, in that order, while there
        # is room; then each act account with gh-token-monitor and its incidents (its key form, the
        # candidate keyc, its whole row when that is all it holds), which no clear row may take the room
        # of; then the clear rows their outcome while there is room.
        kept = 0; full = 1
        for (i = 1; i <= no; i++) { j = ord[i]; if (k[j] <= 1) break; if (length(cand[j, nc[j]]) + 3 > room) { full = 0; break }; got[j] = nc[j]; room -= length(cand[j, nc[j]]) + 3; kept = i }
        for (i = 1; i <= kept; i++) { j = ord[i]; if (keyc[j]) { c = keyc[j]; dl = length(cand[j, c]) - length(cand[j, got[j]]); if (dl <= room) { room -= dl; got[j] = c } } }
        if (full) for (i = kept + 1; i <= no; i++) { j = ord[i]; if (length(cand[j, nc[j]]) + 3 > room) break; got[j] = nc[j]; room -= length(cand[j, nc[j]]) + 3; kept = i }
        if (kept < no) cut = 1
        # Then the rest of the details, in the same order: each row the longest form that fits.
        for (i = 1; i <= kept; i++) { j = ord[i]; for (c = 1; c < got[j]; c++) { dl = length(cand[j, c]) - length(cand[j, got[j]]); if (dl <= room) { room -= dl; got[j] = c; break } } }
        for (i = 1; i <= kept; i++) { j = ord[i]; if (got[j] > 1) cut = 1; if (mach[j]) mrow = " | " cand[j, got[j]]; else acc = acc " | " cand[j, got[j]] }
        print head acc mrow tail (cut ? " +more" : "") }'
}

fleet_main() {
  trap 'fl_cleanup' EXIT
  trap 'fl_cleanup; exit 130' INT TERM HUP
  if [ "$INVENTORY" -eq 1 ]; then fl_inventory; return 0; fi
  FL_TMP=$(/usr/bin/mktemp -d /tmp/blindspot-fleet.XXXXXXXX) || { echo "blindspot failed: no work folder" >&2; return 13; }
  if [ "$LISTONLY" -eq 1 ]; then
    fl_accounts > "$FL_TMP/accounts"
    _nl=0
    while IFS="$FL_US" read -r _n _u _h _r; do
      _nl=$((_nl + 1))
      if [ "$_r" = ok ]; then printf '%-24s will be checked\n' "$_n"; else printf '%-24s %s\n' "$_n" "$(fl_reason_text "$_r")"; fi
    done < "$FL_TMP/accounts"
    [ "$_nl" -eq 0 ] && echo "No accounts to check: a run would report not_checked."
    echo "System accounts (UID below 500, or a name starting with _) are never checked."
    return 0
  fi
  # The Mac's own check comes last, within this reserve: its temp folder finds get half of it and
  # lsof a quarter, at most 20 and 10 seconds, each stopped within 3 seconds of its limit.
  _dl=${DEADLINE:-3000}; _rs=$((_dl / 10)); [ "$_rs" -gt 40 ] && _rs=40
  FM_FIND_S=$((_rs / 2)); [ "$FM_FIND_S" -gt 20 ] && FM_FIND_S=20; [ "$FM_FIND_S" -lt 1 ] && FM_FIND_S=1
  FM_LSOF_S=$((_rs / 4)); [ "$FM_LSOF_S" -gt 10 ] && FM_LSOF_S=10; [ "$FM_LSOF_S" -lt 1 ] && FM_LSOF_S=1
  FL_END=$((SECONDS + _dl - _rs)); FL_DEADLINE_HIT=0
  # The check each account runs, then one version for both files: gird-check.sh's release, from its header.
  FL_FAILED=""; FL_OWFAIL=""
  if [ -n "$FL_PACKED_SHA" ]; then FL_CHECK_SHA=$FL_PACKED_SHA; fl_unpack || FL_FAILED=copy
  else FL_CHECK_SHA=$(fl_sha256 "$FL_CHECK"); fi
  FL_REL=$(/usr/bin/sed -n '1,5{s/^# Blindspot, .*, version \([0-9][0-9.]*\) .*/\1/p;}' "$FL_CHECK" | /usr/bin/head -n 1)
  [ -n "$FL_REL" ] || FL_REL=unknown
  # An account run may name only the key types this file knows, so a gird-check.sh with other key
  # types would have every account's output refused as unexpected: that is named instead, for every
  # account, and nothing is run. Only the key types are compared, not the release: gird-check.sh
  # states its release in its header (line 2), but this file states none to compare it with, so two
  # releases with the same key types are not told apart.
  FL_SKEW=0
  [ "$(/usr/bin/sed -n 's/^PROVIDER_IDS="\(.*\)"$/\1/p' "$FL_CHECK" | /usr/bin/head -n 1)" = "$PROVIDER_IDS" ] || FL_SKEW=1
  FL_AT=$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ); FL_EPOCH=$(/bin/date -u +%s)
  fl_attempt || :   # a folder that cannot be written fails the save at the end, too
  FL_OS="macOS $(/usr/bin/sw_vers -productVersion 2>/dev/null | /usr/bin/tr -cd '0-9.' | /usr/bin/cut -d. -f1-2)"; FL_OS=${FL_OS% }
  # The copy each account runs: gird-check.sh, made once, in a new folder only root can change.
  _src=$FL_CHECK
  if [ -z "$FL_FAILED" ] && [ -f "$_src" ] && [ -r "$_src" ] && FL_COPYDIR=$(/usr/bin/mktemp -d /tmp/blindspot-copy.XXXXXXXX); then
    FL_COPY="$FL_COPYDIR/gird-check.sh"
    { /bin/cp -- "$_src" "$FL_COPY" && /bin/chmod 0644 "$FL_COPY" && /bin/chmod 0755 "$FL_COPYDIR" && fl_copy_ok; } || FL_FAILED=copy
  else FL_FAILED=copy; fi
  fl_accounts > "$FL_TMP/accounts"
  _left=$(/usr/bin/grep -c "${FL_US}ok\$" "$FL_TMP/accounts")
  ROWS=""; OUTS=""; N_NC_RUN=0; N_ACC=0; N_ACT=0; N_UPD=0; N_NC=0; N_PART=0; TERM_VIEW=""; INV=""; OW_ALL=""
  while IFS="$FL_US" read -r _n _u _h _r; do
    N_ACC=$((N_ACC + 1))
    _shown=$(fl_name "$_n")
    FA_stop=""; _row=""
    if [ "$_r" = ok ]; then
      # An equal share of the time left, less the 3 seconds a stop takes, so one stuck account
      # spends only its own share.
      _lim=$(( (FL_END - SECONDS) / (_left > 0 ? _left : 1) - 3 )); _left=$((_left - 1))
      if [ -n "$FL_FAILED" ]; then _r=copy_changed
      elif [ "$FL_SKEW" -eq 1 ]; then _r=release_mismatch
      elif [ "$_lim" -lt 1 ]; then _r=deadline; FL_DEADLINE_HIT=1
      elif ! fl_copy_ok; then _r=copy_changed; FL_FAILED=copy
      else
        # The run is told its time, so its session check stops in time and what it found still reaches root.
        set -- /usr/bin/sudo -n -u "$_n" -H /usr/bin/env -i "PATH=$FL_PATH" "HOME=$_h" "GIRD_CHECK_ACCOUNT_SECONDS=$_lim" /bin/bash "$FL_COPY" --account-run
        [ -n "$FL_LAUNCH" ] && set -- "$FL_LAUNCH" "$@"
        fl_timed "$_lim" "$FL_TMP/out" -- "$@"
        if fl_parse "$FL_TMP/out"; then
          [ "$FL_TIMEOUT" -eq 1 ] && FA_stop=time_limit
        elif [ "$FL_TIMEOUT" -eq 1 ]; then _r=time_limit
        elif [ ! -s "$FL_TMP/out" ]; then _r=sudo
        else _r=bad_output; fi
        [ "$FL_TIMEOUT" -eq 1 ] && [ "$(( (FL_END - SECONDS) ))" -le 0 ] && FL_DEADLINE_HIT=1
      fi
    fi
    if [ "$_r" != ok ]; then
      _out=not_checked
      _row="{\"account\":\"$_shown\",\"complete\":false,\"outcome\":\"not_checked\",\"not_checked\":\"$_r\"$( [ "${FL_LEFT:-0}" = 1 ] && [ "$_r" = time_limit ] && printf ',"processes_left":true')}"
      TERM_VIEW="${TERM_VIEW:+$TERM_VIEW$NL}$(printf '\n  %-44s%s\n    %s' "$_shown" "not checked" "$(fl_reason_text "$_r")")"
      INV="$INV | $_shown: not_checked $_r"
      N_NC=$((N_NC + 1)); N_NC_RUN=$((N_NC_RUN + 1))
    else
      _act=0; _upd=0; _complete=true; _lines=""; _inv=""
      _ia=""; _iu=""; for _x in $FA_incidents; do if [ "$(incident_level "$_x")" = act ]; then _ia="$_ia $_x"; else _iu="$_iu $_x"; fi; done
      # gh-token-monitor runs a destructive command when the stolen token stops working, so stopping it
      # comes before any rotate or revoke the lines below call for, as in the one-person report.
      if [ "$FA_wiper" -eq 1 ]; then _act=1; _lines="$_lines$NL    x  gh-token-monitor is installed: stop and remove it before anyone revokes a GitHub token"; _inv="$_inv; wiper"; fi
      # What an incident leaves that must go before any key is rotated (SANDWORM_MODE's git hooks and MCP
      # servers: its pre-push hook sends npm tokens out), as the person's own report puts it first.
      _first=""; for _x in $_ia $FA_lock_only; do case "$(incident_advice "$_x")" in First\ *) case " $_first " in *" $_x "*) ;; *) _first="$_first $_x" ;; esac ;; esac; done
      _fl=""
      for _x in $_first; do
        case "$_x" in sandworm) _fw=" (git hooks, MCP servers)" ;; claudeext) _fw=" (an SSH key, startup files)" ;; *) _fw="" ;; esac
        _lines="$_lines$NL    x  Remove what the $(incident_name "$_x") leaves$_fw before anyone rotates a key"; _fl="${_fl:+$_fl and }the $(incident_name "$_x")"
      done
      _wait=""; [ "$FA_wiper" -eq 1 ] && _wait="gh-token-monitor is stopped"
      [ -n "$_first" ] && _wait="${_wait:+$_wait and }what $_fl leaves is removed"
      [ -n "$_ia" ] && _act=1
      for _x in $_ia; do _lines="$_lines$NL    x  $(incident_line "$_x" | /usr/bin/sed 's/\. [a-z0-9.-]*$//')"; done
      [ -n "$_ia" ] && _inv="$_inv; incidents$(printf ' %s' $_ia | /usr/bin/tr -s ' ' | /usr/bin/sed 's/^ //; s/ /,/g; s/^/ /')"
      # A bad npm version only in a lockfile, nothing installed: act if that project was installed.
      if [ -n "$FA_lock_only" ]; then
        _act=1; for _x in $FA_lock_only; do _lines="$_lines$NL    x  A lockfile lists $(incident_name "$_x") versions, nothing installed: act now if that project was installed"; done
        _inv="$_inv; lockfile $(printf '%s' "$FA_lock_only" | /usr/bin/tr ' ' ',')"
      fi
      for _x in $_iu; do
        _upd=1; _s=$(incident_summary "$_x")
        if [ -n "$_s" ]; then _lines="$_lines$NL    !  $_s"; else _lines="$_lines$NL    !  $(incident_line "$_x" | /usr/bin/sed 's/\. [a-z0-9.-]*$//')"; fi
      done
      if [ "$FA_planted" -gt 0 ]; then _act=1; _lines="$_lines$NL    x  Files a worm plants in a project, or settings that run one: $FA_planted"; _inv="$_inv; planted $FA_planted"; fi
      if [ -n "$FA_yolo" ]; then _upd=1; for _x in $FA_yolo; do _lines="$_lines$NL    !  $(fl_agent_name "$_x") set to run commands without asking"; done; _inv="$_inv; run-without-asking $(printf '%s' "$FA_yolo" | /usr/bin/tr ' ' ',')"; fi
      if [ -n "$FA_remote" ]; then _upd=1; for _x in $FA_remote; do _lines="$_lines$NL    !  $(fl_agent_name "$_x") allowed to run commands on other machines without asking"; done; _inv="$_inv; remote-commands $(printf '%s' "$FA_remote" | /usr/bin/tr ' ' ',')"; fi
      if [ "$FA_key_files" -gt 0 ]; then
        _act=1; _pn=""; for _x in $FA_key_providers; do _pn="${_pn:+$_pn, }$(fl_prov_name "$_x")"; done
        _lines="$_lines$NL    x  Keys in plain text: $(fl_plural "$FA_key_files" file files)${_pn:+ ($_pn)}"
        _inv="$_inv; keys $FA_key_files${FA_key_providers:+ $(printf '%s' "$FA_key_providers" | /usr/bin/tr ' ' ',')}"
      fi
      if [ "$FA_history_keys" -gt 0 ]; then _act=1; _lines="$_lines$NL    x  Keys typed into shell history: $(fl_plural "$FA_history_keys" file files)"; _inv="$_inv; history $FA_history_keys"; fi
      if [ "$FA_session_files" -gt 0 ]; then _act=1; _lines="$_lines$NL    x  Keys in agent sessions: $(fl_plural "$FA_session_files" file files)"; _inv="$_inv; sessions $FA_session_files"; fi
      if [ "$FA_mcp_token_files" -gt 0 ]; then _act=1; _lines="$_lines$NL    x  Tokens written in MCP configs: $(fl_plural "$FA_mcp_token_files" file files)"; _inv="$_inv; mcp-tokens $FA_mcp_token_files"; fi
      if [ "$FA_allow_list_keys" -gt 0 ]; then _act=1; _lines="$_lines$NL    x  Keys saved in Claude Code allow lists: $(fl_plural "$FA_allow_list_keys" file files)"; _inv="$_inv; allow-lists $FA_allow_list_keys"; fi
      # An SSH key malware adds (its incident is in incidents too): a login to the Mac for the attacker.
      if [ "$FA_ssh_planted" -gt 0 ]; then _act=1; _lines="$_lines$NL    x  SSH keys malware adds, in authorized_keys: $FA_ssh_planted"; _inv="$_inv; ssh-planted $FA_ssh_planted"; fi
      if [ "$FA_ak_links" -gt 0 ]; then _act=1; _lines="$_lines$NL    x  Links to authorized_keys outside .ssh: $FA_ak_links"; _inv="$_inv; ssh-links $FA_ak_links"; fi
      if [ "$FA_ssh_open" -gt 0 ]; then _upd=1; _lines="$_lines$NL    !  $(fl_plural "$FA_ssh_open" "SSH key" "SSH keys") without a passphrase"; _inv="$_inv; ssh-open $FA_ssh_open"; fi
      if [ -n "$FA_tools" ]; then _upd=1; _tn=""; for _x in $FA_tools; do _tn="${_tn:+$_tn, }$(printf '%s\n' "$OUT_TABLE" | /usr/bin/awk -F '|' -v i="$_x" '$1 == i { print $2; exit }')"; done; _lines="$_lines$NL    !  Tools with a security fix to install: $_tn"; _inv="$_inv; update-tools $(printf '%s' "$FA_tools" | /usr/bin/tr ' ' ',')"; fi
      # Found means its CLI or files are there, not that the person used the hosted service: each
      # platform's own summary says what to check, as the person's report does.
      # With gh-token-monitor there, its rotate waits for it, as every rotate in the person's report does.
      if [ -n "$FA_platforms" ]; then _upd=1; for _x in $FA_platforms; do _lines="$_lines$NL    !  $(printf '%s\n' "$PLATFORMS" | /usr/bin/awk -F '|' -v i="$_x" '$1 == i { print $7; exit }')$( [ -n "$_wait" ] && printf ', once %s' "$_wait")"; done; _inv="$_inv; platforms $(printf '%s' "$FA_platforms" | /usr/bin/tr ' ' ',')"; fi
      if [ "$FA_on_open" -gt 0 ]; then _upd=1; _lines="$_lines$NL    !  Project settings that act when an agent or editor opens the folder: $FA_on_open"; _inv="$_inv; on-open $FA_on_open"; fi
      if [ "$FA_to_read" -gt 0 ]; then _upd=1; _lines="$_lines$NL    !  Files named like the ones worms plant, to read: $FA_to_read"; _inv="$_inv; to-read $FA_to_read"; fi
      if [ "$FA_autostart" -gt 0 ]; then _upd=1; _lines="$_lines$NL    !  Projects or agent settings that start a script the way worms do, to check: $FA_autostart"; _inv="$_inv; autostart $FA_autostart"; fi
      for _x in $FA_updates; do _upd=1; _lines="$_lines$NL    !  A version to update: $(incident_name "$_x")"; done
      # An editor extension whose malware runs only on another system: one to remove, not a sign.
      for _x in $FA_remove; do _upd=1; _lines="$_lines$NL    !  An extension to remove, its malware made for another system: $(incident_name "$_x")"; done
      [ -n "$FA_remove" ] && _inv="$_inv; remove $(printf '%s' "$FA_remove" | /usr/bin/tr ' ' ',')"
      # Incidents and package versions at the update level, one item in the inventory value.
      _ul=$(printf '%s\n' $_iu $FA_updates | /usr/bin/awk 'NF && !s[$0]++' | /usr/bin/paste -sd ',' -)
      [ -n "$_ul" ] && _inv="$_inv; update $_ul"
      for _x in $FA_possible; do
        _upd=1
        if [ "$_x" = litellm ]; then _lines="$_lines$NL    !  A leftover file that can come from the LiteLLM malware"
        else _lines="$_lines$NL    !  A startup file named like the one the $(incident_name "$_x") install, with none of them here"; fi
      done
      [ -n "$FA_possible" ] && _inv="$_inv; possible $(printf '%s' "$FA_possible" | /usr/bin/tr ' ' ',')"
      # Markers of this account's in the shared /tmp: another account can leave one through a link, so a
      # possible sign to check, not a finding.
      if [ "$FA_tmp_wiper" -eq 1 ]; then _upd=1; _lines="$_lines$NL    !  gh-token-monitor's logs in /tmp, this account's, nothing else of it: check them before anyone revokes a GitHub token"; _inv="$_inv; tmp-wiper"; fi
      for _x in $FA_tmp_marks; do _upd=1; _lines="$_lines$NL    !  Files named like the $(incident_name "$_x") markers in /tmp, this account's: check them, as another account can link one there"; done
      [ -n "$FA_tmp_marks" ] && _inv="$_inv; tmp-marks $(printf '%s' "$FA_tmp_marks" | /usr/bin/tr ' ' ',')"
      # Its OWASP tags, from the fields fl_parse checked. Tags that could not be worked out leave the
      # account partly checked and the run failed, never clear.
      _owf=0; if fl_owasp_kinds; then _ok=$FL_OWK; else _ok=""; _owf=1; fi
      _why=""
      [ "$FA_sessions_partial" -eq 1 ] && _why="${_why:+$_why, }agent sessions partly checked"
      [ "$FA_not_read" -gt 0 ] && _why="${_why:+$_why, }$(fl_plural "$FA_not_read" "file or folder was" "files or folders were") not read"
      [ "$FA_moved" -eq 1 ] && _why="${_why:+$_why, }a shell profile moves an agent's folders, which this check does not follow"
      [ "$FA_protected" != ok ] && _why="${_why:+$_why, }folders macOS protects were not checked (Full Disk Access)"
      [ -n "$FA_stop" ] && _why="${_why:+$_why, }its check ran out of time"
      [ "$_owf" -eq 1 ] && _why="${_why:+$_why, }its OWASP tags could not be worked out"
      [ -n "$_why" ] && _complete=false
      if [ "$_act" -eq 1 ]; then _out=act; elif [ "$_complete" = false ]; then _out=not_checked; elif [ "$_upd" -eq 1 ]; then _out=review; else _out=clear; fi
      case "$_out" in act) N_ACT=$((N_ACT + 1)) ;; review) N_UPD=$((N_UPD + 1)) ;; not_checked) N_NC=$((N_NC + 1)) ;; esac
      [ "$_complete" = false ] && { _lines="$_lines$NL    ?  Partly checked: $_why"; _inv="$_inv; partial"; }
      _prot=checked; [ "$FA_protected" = ok ] || _prot=not_checked
      # A partly checked account is tagged with what was found, and counted apart.
      [ "$_complete" = false ] && N_PART=$((N_PART + 1))
      while IFS= read -r _l; do [ -n "$_l" ] && OW_ALL="$OW_ALL$N_ACC|$_l$NL"; done <<EOF
$_ok
EOF
      _row="{\"account\":\"$_shown\",\"complete\":$_complete,\"outcome\":\"$_out\",\"agents\":$(fl_json_list "$FA_agents"),\"agents_run_without_asking\":$(fl_json_list "$FA_yolo"),\"agents_run_remote_commands\":$(fl_json_list "$FA_remote"),\"tools_to_update\":$(fl_json_list "$FA_tools"),\"mcp_servers\":$FA_mcp_servers,\"mcp_token_files\":$FA_mcp_token_files,\"key_files\":$FA_key_files,\"key_providers\":$(fl_json_list "$FA_key_providers"),\"history_keys\":$FA_history_keys,\"session_files_with_keys\":$FA_session_files,\"allow_list_keys\":$FA_allow_list_keys,\"ssh_keys_no_passphrase\":$FA_ssh_open,\"authorized_keys_links\":$FA_ak_links,\"authorized_keys_planted_keys\":$FA_ssh_planted,\"planted_files\":$FA_planted,\"possible_signs\":$(fl_json_list "$FA_possible"),\"project_settings_on_open\":$FA_on_open,\"files_to_read\":$FA_to_read,\"scripts_started_like_worms\":$FA_autostart,\"versions_to_update\":$(fl_json_list "$FA_updates"),\"wiper\":$( [ "$FA_wiper" = 1 ] && echo true || echo false),\"lockfile_only_incidents\":$(fl_json_list "$FA_lock_only"),\"extensions_to_remove\":$(fl_json_list "$FA_remove"),\"platforms_found\":$(fl_json_list "$FA_platforms"),\"files_not_checked\":$FA_not_read,\"agent_folders_moved\":$( [ "$FA_moved" = 1 ] && echo true || echo false),\"shared_tmp_markers\":$(fl_json_list "$FA_tmp_marks"),\"shared_tmp_wiper_logs\":$( [ "$FA_tmp_wiper" = 1 ] && echo true || echo false),\"sessions_partly_checked\":$( [ "$FA_sessions_partial" = 1 ] && echo true || echo false),\"protected_folders\":\"$_prot\",\"session_engine\":\"$FA_engine\"$( [ -n "$FA_stop" ] && printf ',"stopped":"time_limit"')$( [ "${FL_LEFT:-0}" = 1 ] && printf ',"processes_left":true')$( [ "$_owf" = 1 ] && printf ',"owasp_failed":true'),\"incidents\":$(fl_json_incidents "$FA_incidents")$( [ "$_owf" -eq 1 ] || printf ',\"owasp\":%s' "$(fl_json_list "$(printf '%s\n' "$_ok" | fl_codes)")")}"
      case "$_out" in act) _word="act now" ;; review) _word="review" ;; not_checked) _word="partly checked" ;; *) _word="nothing found" ;; esac
      TERM_VIEW="${TERM_VIEW:+$TERM_VIEW$NL}$(printf '\n  %-44s%s' "$_shown" "$_word")$_lines"
      INV="$INV | $_shown: $_out$( [ -n "$_inv" ] && printf ' %s' "${_inv#; }")"
    fi
    ROWS="${ROWS:+$ROWS,}$_row"; OUTS="$OUTS$_out$NL"
  done < "$FL_TMP/accounts"
  # The Mac itself.
  fl_machine
  FM_OUT=clear; _ml=""
  for _x in $FM_INC; do
    if [ "$(incident_level "$_x")" = act ]; then FM_OUT=act; _ml="$_ml$NL    x  $(incident_line "$_x" | /usr/bin/sed 's/\. [a-z0-9.-]*$//')"
    else [ "$FM_OUT" = act ] || FM_OUT=review; _ml="$_ml$NL    !  $(incident_line "$_x" | /usr/bin/sed 's/\. [a-z0-9.-]*$//')"; fi
  done
  # Only for the lock root's own process holds: no other finding says what ran as root.
  [ "$FM_ROOTLOADER" -eq 1 ] && _ml="$_ml$NL    A LiteLLM loader running as root holds its lock file: the malware ran as root."
  # Possible signs: root-owned files under a marker's name in /tmp (an account can leave one through a
  # link) and a lock file another account's process holds.
  for _x in $FM_POSS; do [ "$FM_OUT" = act ] || FM_OUT=review; _ml="$_ml$NL    !  Files named like the $(incident_name "$_x") markers in /tmp, root's: check what made them, as an account can link one there"; done
  if [ "$FM_TMPWIPER" -eq 1 ]; then [ "$FM_OUT" = act ] || FM_OUT=review; _ml="$_ml$NL    !  gh-token-monitor's logs in /tmp, root's: check them before anyone revokes a GitHub token"; fi
  # A machine check that did not answer in time leaves the Mac partly checked.
  [ "$FM_COMPLETE" = true ] || { [ "$FM_OUT" = act ] || FM_OUT=not_checked; _ml="$_ml$NL    ?  Partly checked: $FM_WHY"; }
  # The Mac's own OWASP tags: its incidents (data/indicators.tsv holds act-level ones only, and the
  # LiteLLM loader is one), whether its check was complete or not. Its possible signs are leads.
  _mo=""; [ -n "$FM_INC" ] && _mo=$(printf '%s\n' "$OWASP_TABLE" | /usr/bin/awk -F '|' '$6 == "machine:incidents" { print $2 "|" $1 "|" $5 "|" $3 "|" $4 }')
  while IFS= read -r _l; do [ -n "$_l" ] && OW_ALL="${OW_ALL}M|$_l$NL"; done <<EOF
$_mo
EOF
  MACHINE="{\"complete\":$FM_COMPLETE,\"outcome\":\"$FM_OUT\",\"agents\":$(fl_json_list "$FM_AGENTS"),\"possible_signs\":$(fl_json_list "$FM_POSS"),\"shared_tmp_wiper_logs\":$( [ "$FM_TMPWIPER" -eq 1 ] && echo true || echo false),\"incidents\":$(fl_json_incidents "$FM_INC"),\"owasp\":$(fl_json_list "$(printf '%s\n' "$_mo" | fl_codes)")}"
  _mi=$(printf '%s' "$FM_INC" | /usr/bin/tr ' ' ','); _mp=$(printf '%s' "$FM_POSS" | /usr/bin/tr ' ' ',')
  [ "$FM_OUT" != clear ] && INV="$INV | machine: $FM_OUT${_mi:+ incidents $_mi}${_mp:+; possible $_mp}$( [ "$FM_TMPWIPER" -eq 1 ] && printf '; tmp-wiper')"
  OUTS="$OUTS$FM_OUT$NL"
  [ "$N_ACC" -eq 0 ] && OUTS="${OUTS}not_checked$NL"
  [ -n "$FL_FAILED" ] && OUTS="${OUTS}failed$NL"
  [ -n "$FL_OWFAIL" ] && OUTS="${OUTS}failed$NL"
  OUTCOME=$(printf '%s' "$OUTS" | fl_worst)
  # The two-file install the one file replaces: its daily item would still run beside this one.
  FL_OLDINST=false
  for _x in gird-fleet.sh gird-check.sh; do { [ -L "$FL_OLD/$_x" ] || [ -e "$FL_OLD/$_x" ]; } && FL_OLDINST=true; done
  [ "$FL_OLDINST" = true ] && INV="$INV | old-install"
  _short=$(printf '%s' "$FL_AT" | /usr/bin/cut -c1-16)Z
  # The OWASP part, by risk: how many checked accounts have it, +mac when the Mac has it. Every account
  # not checked, and every one partly checked, is counted beside it, so a count never reads as the
  # rest being free of the risk. Nothing tagged leaves it out: it never says none.
  N_COUNTED=$((N_ACC - N_NC_RUN))
  OW_RISKS=$(printf '%s' "$OW_ALL" | fl_owasp)
  _owsum=""; _owinv=""; _owrj=""
  while IFS='|' read -r _or _on _oa _om _ol _ok; do
    [ -n "$_or" ] || continue
    _owsum="${_owsum:+$_owsum,}$_or:$_oa$( [ "$_om" = 1 ] && printf '+mac')"
    _owinv="${_owinv:+$_owinv }owasp.$_or:$_oa$( [ "$_om" = 1 ] && printf '+mac')"
    _owrj="${_owrj:+$_owrj,}{\"id\":\"$_or\",\"name\":\"$_on\",\"accounts\":$_oa,\"machine\":$( [ "$_om" = 1 ] && echo true || echo false),\"findings\":$(fl_json_list "$_ok")}"
  done <<EOF
$OW_RISKS
EOF
  if [ -n "$_owsum" ]; then
    _owinv="$_owinv; counted $N_COUNTED"; _owsum=" owasp=$_owsum;counted:$N_COUNTED"
    [ "$N_NC_RUN" -gt 0 ] && { _owsum="$_owsum;not_counted:$N_NC_RUN"; _owinv="$_owinv; not-counted $N_NC_RUN"; }
    [ "$N_PART" -gt 0 ] && { _owsum="$_owsum;partial:$N_PART"; _owinv="$_owinv; partial $N_PART"; }
  fi
  # Every cause the tags failed for, in the JSON and the summary line as well as the terminal view.
  _owfs=""; [ -n "$FL_OWFAIL" ] && _owfs=" owasp_failed=$(printf '%s' "$FL_OWFAIL" | /usr/bin/tr ' ' ',')"
  _owsum="$_owsum$_owfs"
  OWASP_JSON="{\"accounts_counted\":$N_COUNTED,\"accounts_not_checked\":$N_NC_RUN,\"accounts_partly_checked\":$N_PART,\"failed_because\":$(fl_json_list "$FL_OWFAIL"),\"risks\":[$_owrj]}"
  _sx=""; [ "$FL_OLDINST" = true ] && _sx=" old_install=yes"
  SUMMARY="blindspot $OUTCOME accounts=$N_ACC act=$N_ACT review=$N_UPD not_checked=$N_NC v=$FL_REL at=$FL_AT$_owsum$_sx"
  # The inventory value (fl_value), with the OWASP token only when it fits; the saved file has the rest.
  INVENTORY_V=$(fl_value "v1 $OUTCOME $_short" "$INV" "$N_ACC" "$_owinv")
  JSON_DOC="{
  \"blindspot\": \"1\",
  \"script\": \"$FL_REL\",
  \"checked_at\": \"$FL_AT\",
  \"checked_epoch\": $FL_EPOCH,
  \"os\": \"$FL_OS\",
  \"outcome\": \"$OUTCOME\",
  \"deadline_reached\": $( [ "$FL_DEADLINE_HIT" -eq 1 ] && echo true || echo false),
  \"old_install\": $FL_OLDINST,
  \"accounts\": [$ROWS],
  \"machine\": $MACHINE,
  \"owasp\": $OWASP_JSON,
  \"summary\": \"$SUMMARY\",
  \"inventory\": \"$INVENTORY_V\",
  \"learn_more\": \"https://gird.ai/argus\"
}"
  FL_SAVED=1; fl_save "$JSON_DOC" || { FL_SAVED=0; OUTCOME=failed; }
  [ "$FL_SAVED" -eq 1 ] && { /bin/rm -f -- "$FL_STATE/refused"; fl_keep; }
  if [ "$FL_SAVED" -eq 0 ]; then
    SUMMARY="blindspot failed accounts=$N_ACC act=$N_ACT review=$N_UPD not_checked=$N_NC v=$FL_REL at=$FL_AT$_owsum$_sx"
    JSON_DOC=$(printf '%s\n' "$JSON_DOC" | /usr/bin/sed 's/^  "outcome": "[a-z_]*",$/  "outcome": "failed",/')
  fi
  if [ "$JSON" -eq 1 ]; then printf '%s\n' "$JSON_DOC"
  elif [ "$SUMOUT" -eq 1 ]; then printf '%s\n' "$SUMMARY"
  else
    _nck=$((N_ACC - N_NC_RUN))
    if [ "$_nck" -eq "$N_ACC" ]; then printf '\n  This Mac: %s checked\n' "$(fl_plural "$N_ACC" "account" "accounts")"
    else printf '\n  This Mac: %s of %s checked\n' "$_nck" "$(fl_plural "$N_ACC" "account" "accounts")"; fi
    printf '%s\n' "$TERM_VIEW"
    # The word is set first: bash 3.2, macOS's own, ends a $( ) at a case pattern's ")".
    case "$FM_OUT" in act) _mw="act now" ;; not_checked) _mw="partly checked" ;; *) _mw=review ;; esac
    if [ -n "$_ml" ]; then printf '\n  %-44s%s%s\n' "This Mac" "$_mw" "$_ml"; fi
    if [ -n "$OW_RISKS" ]; then
      printf '\n  OWASP Agentic Top 10\n'
      while IFS='|' read -r _or _on _oa _om _ol _ok; do
        [ -n "$_or" ] || continue
        if [ "$_oa" -gt 0 ]; then _owt="$_oa of $(fl_plural "$N_COUNTED" "checked account" "checked accounts")$( [ "$_om" = 1 ] && printf ' and this Mac')"; else _owt="this Mac"; fi
        printf '    %s %s  %s (%s)\n' "$_or" "$_on" "$_owt" "$_ol"
      done <<EOF
$OW_RISKS
EOF
      [ "$N_NC_RUN" -gt 0 ] && printf '    Not counted: %s not checked\n' "$(fl_plural "$N_NC_RUN" account accounts)"
      [ "$N_PART" -gt 0 ] && printf '    %s\n' "$(fl_plural "$N_PART" "account partly checked: its tags may be incomplete" "accounts partly checked: their tags may be incomplete")"
    fi
    [ -n "$FL_FAILED" ] && printf '\n  The run stopped: the script copy each account runs was changed.\n'
    [ "$FL_OLDINST" = true ] && printf '\n  An older install of Blindspot, two files and a daily MDM item, is still on this Mac.\n  Remove its daily item first, then its install item and its two files (keep rg if you installed\n  ripgrep): docs/fleet.md, Moving from two files.\n'
    for _x in $FL_OWFAIL; do
      case "$_x" in
        code) printf '\n  The run failed: no OWASP tags were worked out, as the rule that works them out holds a line root does not run.\n' ;;
        nopath) printf '\n  The run failed: no OWASP tags were worked out, as %s is not an empty folder only root can change.\n' "$FL_NOPATH" ;;
        rule) printf '\n  The run failed: the rule that works out the OWASP tags did not run cleanly.\n' ;;
      esac
    done
    if [ "$FL_SAVED" -eq 1 ]; then printf '\n  Saved: %s/last.json\n' "$FL_STATE"; else printf '\n  Not saved: %s could not be written safely.\n' "$FL_STATE"; fi
    if [ "$TTY" -eq 1 ]; then
      if [ "$OUTCOME" = clear ]; then _a1="Nothing found on this Mac today."; else _a1="This is one Mac, checked once."; fi
      printf '\n  %s Argus shows every AI agent on every Mac as it\n  runs, who owns it and what it may reach. Roll it out through the MDM you\n  already use: gird.ai/argus\n\n' "$_a1"
    fi
  fi
  if [ "$OUTCOME" = failed ]; then return 13; fi
  [ "$EXITZERO" -eq 1 ] && return 0
  case "$OUTCOME" in clear) return 0 ;; act) return 10 ;; review) return 11 ;; *) return 12 ;; esac
}
fleet_main
exit $?
# >>> packed-check: gird-check.sh without its game, written into blindspot-fleet.sh by tools/gen.sh; empty here.
# <<< packed-check
