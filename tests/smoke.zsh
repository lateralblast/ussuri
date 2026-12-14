#!/usr/bin/env zsh
#
# Smoke tests for ussuri.zsh
#
# Usage: zsh tests/smoke.zsh [test-name-filter]
#
# Everything runs in a throwaway $HOME with stubbed commands (defaults, brew, sudo, rbenv...)
# and against a copy of the script whose Homebrew location points at a stub brew, so nothing
# here touches the real system. Add a test by writing a function called test_<something>.

ROOT="${0:A:h:h}"
SRC="${ROOT}/ussuri.zsh"
TMP=$( mktemp -d )
trap 'rm -rf "${TMP}"' EXIT

# As the script does at its top level (a typeset inside a function would only be local)

typeset -U path

# The OS and kernel the sandbox pretends to be, so the tests behave the same on any host (a test that is
# about Linux sets USSURI_OS=linux itself). TEST_PATH_PREFIX goes in front of the sandbox's PATH, for
# trying another userland, e.g. GNU tools on a Mac: TEST_PATH_PREFIX=/opt/homebrew/opt/coreutils/libexec/gnubin:
# Root runs the package manager directly; anyone else through sudo (the script does the same)
SUDO_WORD="sudo "
(( UID == 0 )) && SUDO_WORD=""
# What the stub logs for the debconf setting: through sudo it sees "sudo env DEBIAN_FRONTEND=... apt ...", as root
# only the apt it is given, so there the variable itself is not checked
DEBCONF_WORD="${SUDO_WORD}env DEBIAN_FRONTEND=noninteractive "
(( UID == 0 )) && DEBCONF_WORD=""

TEST_OS_ENV=( USSURI_OS="${TEST_OS:-darwin}" USSURI_OS_REL="${TEST_OS_REL:-27.2.0}" )

STUBS="${TMP}/stubs"
LOG="${TMP}/calls.log"
SCRIPT="${TMP}/ussuri.zsh"
PASS=0
FAIL=0
EXTRA_ENV=()

# Output helpers

ok () {
  print -r -- "  ok    $1"
  PASS=$(( PASS + 1 ))
}

bad () {
  print -r -- "  FAIL  $1${2:+ ($2)}"
  FAIL=$(( FAIL + 1 ))
}

check () {
  if [[ "$2" == "$3" ]]; then
    ok "$1"
  else
    bad "$1" "got [$2], expected [$3]"
  fi
}

# Number of files matching a glob pattern

nfiles () {
  local f
  f=( ${~1}(N) )
  print -r -- "${#f}"
}

# Number of logged calls starting with the given text

calls () {
  local n
  n=$( grep -c "^$1" "${LOG}" 2> /dev/null )
  print -r -- "${n:-0}"
}

# Stubs

stub () {
  print -r -- "#!/bin/sh" > "${STUBS}/$1"
  print -r -- "$2" >> "${STUBS}/$1"
  chmod +x "${STUBS}/$1"
}

make_stubs () {
  mkdir -p "${STUBS}" "${TMP}/brew/bin"
  : > "${TMP}/installed.txt"
  : > "${TMP}/taps.txt"
  : > "${TMP}/casks.txt"
  grep -v -E '^[[:space:]]*(#|$)' "${ROOT}/files/packages/macos.cask" > "${TMP}/shipped-casks.txt"
  : > "${TMP}/leaves.txt"
  stub defaults "echo \"defaults \$*\" >> ${LOG}; [ \"\$1\" = write ] && exit 0; exit 1"
  stub chflags  "echo \"chflags \$*\" >> ${LOG}"
  stub killall  "echo \"killall \$*\" >> ${LOG}"
  # brew: list is the installed formulae and casks together (installed.txt), list --cask the casks alone
  # (casks.txt), leaves the top level formulae (leaves.txt), tap the taps (taps.txt)
  cat > "${STUBS}/brew" << 'EOF'
#!/bin/sh
echo "brew $*" >> __LOG__
case "$1 $2" in
  "list --cask") cat __TMP__/casks.txt __TMP__/shipped-casks.txt; exit 0 ;;
  "list --formula") cat __TMP__/installed.txt; exit 0 ;;
esac
# plain "brew list" is the formulae and the casks together, as the real one is
# (shipped-casks.txt is the casks in files/packages/macos.cask, counted as installed: the fixtures are a machine that has them)
[ "$1" = list ] && { cat __TMP__/installed.txt; cat __TMP__/casks.txt __TMP__/shipped-casks.txt; }
[ "$1" = leaves ] && cat __TMP__/leaves.txt
[ "$1" = tap ] && [ -z "$2" ] && cat __TMP__/taps.txt
# A current brew has the trust command (listed by brew commands) unless the test makes an older one
[ "$1" = commands ] && [ ! -f __TMP__/no-trust ] && echo trust
# As the real one: no output when its bin is already first in PATH (the script puts it there), so a cache built that way is empty
[ "$1" = shellenv ] && case "${PATH}" in __TMP__/brew/bin:__TMP__/brew/sbin:*) ;; *) echo 'export HOMEBREW_PREFIX=/stub' ;; esac
exit 0
EOF
  sed -i.bak "s#__LOG__#${LOG}#; s#__TMP__#${TMP}#g" "${STUBS}/brew"
  chmod +x "${STUBS}/brew"
  stub sudo     "echo \"sudo \$*\" >> ${LOG}; case \"\$1\" in -n) exit 1;; visudo) shift; [ -x /usr/sbin/visudo ] && exec /usr/sbin/visudo \"\$@\";; install) cp \"\$4\" ${TMP}/sudoers.out; chmod \"\$3\" ${TMP}/sudoers.out;; esac; exit 0"
  stub rbenv    "echo \"rbenv \$*\" >> ${LOG}; [ \"\$1\" = init ] && printf 'export RBENV_SHELL=zsh\ncommand rbenv rehash 2>/dev/null || true\n'; exit 0"
  # What real pyenv prints for "init -", including the line that forks bash to tidy PATH
  cat > "${TMP}/pyenv.init" << 'EOF'
PATH="$(bash --norc -ec 'IFS=:; paths=($PATH); 
for i in ${!paths[@]}; do 
if [[ ${paths[i]} == "''/x/.pyenv/shims''" ]]; then unset '\''paths[i]'\''; 
fi; done; 
echo "${paths[*]}"')"
export PATH="/x/.pyenv/shims:${PATH}"
export PYENV_SHELL=zsh
command pyenv rehash 2>/dev/null || true
EOF
  stub pyenv    "echo \"pyenv \$*\" >> ${LOG}; [ \"\$1\" = init ] && cat ${TMP}/pyenv.init; exit 0"
  # zoxide init prints the same text every time; this one sets a variable so a test can see it was used
  stub zoxide "echo \"zoxide \$*\" >> ${LOG}; [ \"\$1\" = init ] && printf 'export ZOXIDE_INIT_RAN=1\\n__zoxide_z () { :; }\\n'; exit 0"
  # atuin: init prints text that records the flags it was asked for; anything else is just logged
  stub atuin "echo \"atuin \$*\" >> ${LOG}; [ \"\$1 \$2\" = 'init zsh' ] && printf 'export ATUIN_INIT_FLAGS=\"%s\"\\n' \"\$*\"; exit 0"
  # git: anything that would clone from the network is refused (and logged), so a test can never download a
  # repository (a login on Linux clones nerd-fonts, which is hundreds of megabytes). Everything else is real git
  REAL_GIT=$( command -v git )
  stub git "case \"\$*\" in *clone*https://*|*clone*http://*|*clone*ssh://*|*clone*git://*|*clone*git@*) echo \"git \$* BLOCKED: tests must not clone from the network\" >> ${LOG}; echo 'git: network clones are blocked in the tests' >&2; exit 1;; esac; exec ${REAL_GIT} \"\$@\""
  stub oh-my-posh "echo \"oh-my-posh \$*\" >> ${LOG}; exit 0"
  cp "${TMP}/stubs/brew" "${TMP}/brew/bin/brew"
  # Point the copy of the script at the stub brew. If the pattern goes missing the real brew
  # could be used, so refuse to run rather than carry on.
  sed "s#/opt/homebrew/bin/brew /usr/local/homebrew/bin/brew /usr/local/bin/brew#${TMP}/brew/bin/brew#" "${SRC}" > "${SCRIPT}"
  if ! grep -q "${TMP}/brew/bin/brew" "${SCRIPT}"; then
    print -r -- "Cannot point the script at the stub brew (brew candidate list changed?), refusing to run"
    exit 2
  fi
}

# Fresh sandbox home with everything an inline (login) run expects to already be present,
# so it never tries to clone or install anything

new_home () {
  H="${TMP}/${HOME_NAME:-home}"
  rm -rf "${H}"
  mkdir -p "${H}/Library" "${H}/.ussuri/files" "${H}/.zinit" "${H}/.rbenv/bin" "${H}/.pyenv/bin" "${H}/.oh-my-posh"
  cp -R "${ROOT}/files/"* "${H}/.ussuri/files/"
  cp "${ROOT}/files/p10k/p10k.zsh" "${H}/.p10k.zsh"
  print -r -- 'zinit () { :; }' > "${H}/.zinit/zinit.zsh"
  print -r -- 'font-fira-code-nerd-font' > "${TMP}/installed.txt"
  : > "${TMP}/taps.txt"; : > "${TMP}/casks.txt"; : > "${TMP}/leaves.txt"
  cat "${TMP}/installed.txt" "${TMP}/shipped-casks.txt" > "${H}/.ussuri/brew.list"
  : > "${LOG}"
}

# Run the script in the sandbox. PATH deliberately leaves out /opt/homebrew

run () {
  env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh "${SCRIPT}" "$@"
}

# Run with a time limit (for anything that could hang)

run_limited () {
  env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" perl -e 'alarm 15; exec @ARGV' zsh "${SCRIPT}" "$@"
}

# Pull a function out of the script so it can be tested on its own

load_function () {
  eval "$( sed -n "/^$1 () {/,/^}/p" "${SRC}" )"
}

# Run the script on a pseudo terminal, answering every y/n prompt with the given answer

run_on_tty () {
  local answer="$1"
  shift
  python3 - "${answer}" env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm "${TEST_OS_ENV[@]}" \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    zsh "${SCRIPT}" "$@" << 'EOF'
import os, pty, select, sys, time
answer = (sys.argv[1] + "\n").encode()
argv = sys.argv[2:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(argv[0], argv)
seen = b""
deadline = time.time() + 30
while time.time() < deadline:
    ready, _, _ = select.select([fd], [], [], 0.5)
    if not ready:
        continue
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    seen += data
    if b"[y/n]" in data:
        os.write(fd, answer)
sys.stdout.write(seen.decode("utf-8", "replace"))
os.waitpid(pid, 0)
EOF
}

# A sandbox home that looks like a complete, healthy install (the doctor should find nothing wrong)

healthy_home () {
  new_home
  cp "${SCRIPT}" "${H}/.zshrc"
  mkdir -p "${H}/.zinit" "${H}/.rbenv/plugins/ruby-build" "${H}/.pyenv" "${H}/.oh-my-posh" "${H}/Library/Fonts"
  print -r -- "#!/bin/sh" > "${H}/.oh-my-posh/oh-my-posh"; chmod +x "${H}/.oh-my-posh/oh-my-posh"
  : > "${H}/Library/Fonts/FiraCodeNerdFont-Regular.ttf"
  : > "${H}/.ussuri/defaults.stamp"
}

# Dotfiles laid out in layers: common, a named profile, and a specific host

make_dotfiles () {
  local d="${H}/.ussuri/dotfiles"
  mkdir -p "${d}/common/.config/app" "${d}/profiles/work" "${d}/hosts/box/.config/app"
  print -r -- "common gitconfig" > "${d}/common/.gitconfig"
  print -r -- "common app"       > "${d}/common/.config/app/conf"
  print -r -- "work gitconfig"   > "${d}/profiles/work/.gitconfig"
  print -r -- "box app"          > "${d}/hosts/box/.config/app/conf"
  print -r -- "only on box"      > "${d}/hosts/box/.hostonly"
  : > "${d}/common/.DS_Store"
}

# Backups of ~/.zshrc the way --install makes them, with known ages (oldest first)

make_backups () {
  local d="${H}/.ussuri"
  printf '%s\n' "# my original zshrc" > "${d}/.zshrc.01_01_2026_10_00_00"
  printf '%s\n' "# Version: 1.0.0" 'SCRIPT_NAME="ussuri"' > "${d}/.zshrc.02_02_2026_10_00_00"
  printf '%s\n' "# Version: 1.2.0" 'SCRIPT_NAME="ussuri"' > "${d}/.zshrc.03_03_2026_10_00_00"
  touch -t 202601011000 "${d}/.zshrc.01_01_2026_10_00_00"
  touch -t 202602021000 "${d}/.zshrc.02_02_2026_10_00_00"
  touch -t 202603031000 "${d}/.zshrc.03_03_2026_10_00_00"
  printf '%s\n' "# Version: 1.4.2" 'SCRIPT_NAME="ussuri"' > "${H}/.zshrc"
}

# A defaults stub that remembers what is written to it, so what was applied can be read back
# (the plain stub forgets everything, so every setting looks unset)

use_stateful_defaults () {
  DEFAULTS_DB="${TMP}/defaults.db"
  : > "${DEFAULTS_DB}"
  stub defaults "echo \"defaults \$*\" >> ${LOG}
db=${DEFAULTS_DB}
case \"\$1\" in
  read)
    v=\$( grep -F \"\$2|\$3|\" \"\$db\" | tail -1 )
    [ -z \"\$v\" ] && exit 1
    printf '%s\\n' \"\${v#\$2|\$3|}\"; exit 0 ;;
  write)
    v=\"\$5\"; [ \"\$v\" = true ] && v=1; [ \"\$v\" = false ] && v=0
    echo \"\$2|\$3|\$v\" >> \"\$db\"; exit 0 ;;
esac
exit 1"
}

use_plain_defaults () {
  stub defaults "echo \"defaults \$*\" >> ${LOG}; [ \"\$1\" = write ] && exit 0; exit 1"
}

# A gsettings stub with a remembered state. Keys not in the state do not exist (as on a desktop without them).
# State lines are schema|key|value, values written the way gsettings prints them (true, 'text', uint32 250)

use_gsettings () {
  GSETTINGS_DB="${TMP}/gsettings.db"
  : > "${GSETTINGS_DB}"
  stub gsettings "echo \"gsettings \$*\" >> ${LOG}
db=${GSETTINGS_DB}
case \"\$1\" in
  get)
    v=\$( grep -F \"\$2|\$3|\" \"\$db\" | tail -1 )
    [ -z \"\$v\" ] && exit 1
    printf '%s\\n' \"\${v#\$2|\$3|}\"; exit 0 ;;
  set)
    old=\$( grep -F \"\$2|\$3|\" \"\$db\" | tail -1 )
    pre=''; case \"\${old#\$2|\$3|}\" in 'uint32 '*) pre='uint32 ';; esac
    grep -v -F \"\$2|\$3|\" \"\$db\" > \"\$db.n\"; mv \"\$db.n\" \"\$db\"
    echo \"\$2|\$3|\$pre\$4\" >> \"\$db\"; exit 0 ;;
esac
exit 1"
}

# Fill the state with every key the script knows, all with a wrong value (or with the right one)

seed_gsettings () {
  local line schema key value WRONG="$1"
  grep -E '^  set_linux_default ' "${SRC}" | while read -r line; do
    eval "set -- ${line#set_linux_default }"
    schema="$1"; key="$2"; value="$3"
    if [[ "${WRONG}" == wrong ]]; then
      case "${value}" in true) value=false;; false) value=true;; uint32*) value="uint32 1";; *) value="'wrong'";; esac
    fi
    print -r -- "${schema}|${key}|${value}" >> "${GSETTINGS_DB}"
  done
}

# Stubs for every Linux package manager, logging what they are asked to do

make_linux_stubs () {
  local c
  for c in apt apt-get pacman dnf apk nix; do
    stub "${c}" "echo \"${c} \$*\" >> ${LOG}; exit 0"
  done
  stub dpkg "echo \"dpkg \$*\" >> ${LOG}; printf 'ii  git  1.0 all x\\n'"
  stub rpm  "echo \"rpm \$*\" >> ${LOG}; printf 'git\\n'"
  # the explicitly installed packages (${TMP}/manual.txt, one per line), for the drift report
  stub apt-mark "echo \"apt-mark \$*\" >> ${LOG}; cat ${TMP}/manual.txt 2> /dev/null; exit 0"
  stub pacman "echo \"pacman \$*\" >> ${LOG}; case \"\$1\" in -Q) printf 'git 1.0\\n';; -Qqe) cat ${TMP}/manual.txt 2> /dev/null;; esac; exit 0"
  stub dnf "echo \"dnf \$*\" >> ${LOG}; [ \"\$1\" = repoquery ] && cat ${TMP}/manual.txt 2> /dev/null; exit 0"
  stub apk "echo \"apk \$*\" >> ${LOG}; [ \"\$1\" = info ] && printf 'git\\n'; exit 0"
}

# The stubs make_linux_stubs adds, taken away again so one test's package managers aren't there for the next

remove_linux_stubs () {
  local c
  for c in apt apt-get pacman dnf apk nix dpkg rpm; do
    rm -f "${STUBS}/${c}"
  done
}

# Run the package check (-P) as the given distro, with an installed list that has only git

linux_packages () {
  local manager="$1" osid="$2" like="$3" listfile="$4"
  new_home
  print -r -- "ID=${osid}" > "${TMP}/os-release"
  [[ -n "${like}" ]] && print -r -- "ID_LIKE=\"${like}\"" >> "${TMP}/os-release"
  print -r -- "git" > "${H}/.ussuri/${manager}.list"
  EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" )
  : > "${LOG}"
  run -P > /dev/null 2>&1
  EXTRA_ENV=()
}

# Local stand-ins for the four tool installers. Each logs how it was called (arguments and the
# environment variable it cares about) and creates a stub of the tool where the real one would go

make_tool_installers () {
  local d="${TMP}/tools" f
  mkdir -p "${d}"
  # The tools the installers drop in place. __LOG__ is replaced with the log file when they are made
  cat > "${d}/fnm.stub" << 'EOF'
#!/bin/sh
echo "fnm $*" >> __LOG__
[ "$1" = env ] && echo "export FNM_ENV_RAN=1"
exit 0
EOF
  cat > "${d}/rustup.stub" << 'EOF'
#!/bin/sh
echo "rustup $*" >> __LOG__
exit 0
EOF
  cat > "${d}/uv.stub" << 'EOF'
#!/bin/sh
echo "uv $*" >> __LOG__
exit 0
EOF
  cat > "${d}/mise.stub" << 'EOF'
#!/bin/sh
echo "mise $*" >> __LOG__
[ "$1" = activate ] && echo "export MISE_ACTIVATED=1"
exit 0
EOF
  for f in fnm rustup uv mise; do
    sed "s#__LOG__#${LOG}#" "${d}/${f}.stub" > "${d}/${f}.tool"
  done
  # The installers: log how they were called, then put the tool where the real one would go
  cat > "${d}/fnm.sh" << EOF
#!/bin/sh
echo "installer fnm \$*" >> ${LOG}
dir=; while [ \$# -gt 0 ]; do [ "\$1" = --install-dir ] && dir=\$2; shift; done
mkdir -p "\$dir"; cp ${d}/fnm.tool "\$dir/fnm"; chmod +x "\$dir/fnm"
EOF
  cat > "${d}/rustup.sh" << EOF
#!/bin/sh
echo "installer rustup \$*" >> ${LOG}
mkdir -p "${H}/.cargo/bin"; cp ${d}/rustup.tool "${H}/.cargo/bin/rustup"; chmod +x "${H}/.cargo/bin/rustup"
EOF
  cat > "${d}/uv.sh" << EOF
#!/bin/sh
echo "installer uv no_modify_path=\${UV_NO_MODIFY_PATH:-unset}" >> ${LOG}
mkdir -p "${H}/.local/bin"; cp ${d}/uv.tool "${H}/.local/bin/uv"; chmod +x "${H}/.local/bin/uv"
EOF
  cat > "${d}/mise.sh" << EOF
#!/bin/sh
echo "installer mise path=\${MISE_INSTALL_PATH:-unset}" >> ${LOG}
dest="\${MISE_INSTALL_PATH:-${H}/.local/bin/mise}"
mkdir -p "\$(dirname "\$dest")"; cp ${d}/mise.tool "\$dest"; chmod +x "\$dest"
EOF
  TOOL_ENV=( FNM_INSTALL_URL="file://${d}/fnm.sh" RUSTUP_INSTALL_URL="file://${d}/rustup.sh" UV_INSTALL_URL="file://${d}/uv.sh" MISE_INSTALL_URL="file://${d}/mise.sh" )
}

# Source the script as a login shell would and print the history state it leaves behind
# (options only exist in the shell that sets them, so they have to be read back from inside it)

history_state () {
  env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "size=${HISTSIZE} save=${SAVEHIST} file=${HISTFILE} dups=${options[histignoredups]} space=${options[histignorespace]} find=${options[histfindnodups]} blanks=${options[histreducebLanks]:-${options[histreduceblanks]}} share=${options[sharehistory]}"' zsh "${SCRIPT}"
}

# Source the script as a login shell and say which prompt engine's setup ran (the sandbox p10k config
# sets a variable when it is sourced, and the oh-my-posh stub logs its init)

prompt_state () {
  print -r -- 'export P10K_SOURCED=1' > "${H}/.p10k.zsh"
  : > "${LOG}"
  env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1; print -r -- "p10k=${P10K_SOURCED:-no} engine=${PROMPT_ENGINE:-unset}"' zsh "${SCRIPT}" > "${TMP}/prompt.out"
  print -r -- "$( cat "${TMP}/prompt.out" ) posh=$( calls 'oh-my-posh init zsh' )"
}

# A release the way GitHub serves one: a tarball with one top directory holding the script and files/.
# files/zinit/brandnew.zsh is new, files/packages/macos.brew is changed, files/packages/ubuntu.apt is not

make_release () {
  local version="$1" d="${TMP}/rel/ussuri-main"
  rm -rf "${TMP}/rel"
  mkdir -p "${d}/files/zinit" "${d}/files/packages"
  sed "s/^# Version: .*/# Version: ${version}/" "${SCRIPT}" > "${d}/ussuri.zsh"
  print -r -- "# a list that did not exist before" > "${d}/files/zinit/brandnew.zsh"
  cp "${ROOT}/files/packages/macos.brew" "${d}/files/packages/macos.brew"
  print -r -- "a-new-package" >> "${d}/files/packages/macos.brew"
  cp "${ROOT}/files/packages/ubuntu.apt" "${d}/files/packages/ubuntu.apt"
  tar -czf "${TMP}/rel.tgz" -C "${TMP}/rel" ussuri-main
  RELEASE_ENV=( SCRIPT_URL="file://${d}/ussuri.zsh" UPDATE_URL="file://${TMP}/rel.tgz" )
}

# Run -U against the copy of the script in ${TMP}/live (so the real one is not replaced)

run_update () {
  mkdir -p "${TMP}/live"
  cp "${SCRIPT}" "${TMP}/live/ussuri.zsh"
  ( SCRIPT="${TMP}/live/ussuri.zsh"; EXTRA_ENV=( "${RELEASE_ENV[@]}" "${UPDATE_ENV[@]}" ); run -U "$@" 2>&1 )
}

# A defaults stub that remembers types as well as values, and supports read-type and delete, like the
# real one. State lines are domain|key|type|value (type: boolean, integer, float, string, array...).
# Writes to com.apple.addressbook are accepted and silently ignored, as they are on a real Mac where that
# domain doesn't take (an apply must not claim to have changed it)

use_typed_defaults () {
  DEFAULTS_DB="${TMP}/defaults.db"
  : > "${DEFAULTS_DB}"
  cat > "${STUBS}/defaults" << 'EOF'
#!/bin/sh
echo "defaults $*" >> __LOG__
db=__DB__
case "$1" in
  read)
    v=$(grep -F "$2|$3|" "$db" | tail -1)
    [ -z "$v" ] && exit 1
    rest=${v#"$2|$3|"}
    printf '%s\n' "${rest#*|}"; exit 0 ;;
  read-type)
    v=$(grep -F "$2|$3|" "$db" | tail -1)
    [ -z "$v" ] && exit 1
    rest=${v#"$2|$3|"}
    echo "Type is ${rest%%|*}"; exit 0 ;;
  write)
    [ "$2" = com.apple.addressbook ] && exit 0
    val=$5
    case "$4" in
      -bool) tn=boolean; [ "$val" = true ] && val=1; [ "$val" = false ] && val=0 ;;
      -int) tn=integer ;;
      -float) tn=float ;;
      *) tn=string ;;
    esac
    grep -v -F "$2|$3|" "$db" > "$db.n"; mv "$db.n" "$db"
    echo "$2|$3|$tn|$val" >> "$db"; exit 0 ;;
  delete)
    grep -v -F "$2|$3|" "$db" > "$db.n"; mv "$db.n" "$db"; exit 0 ;;
esac
exit 1
EOF
  sed -i.bak "s#__LOG__#${LOG}#; s#__DB__#${DEFAULTS_DB}#" "${STUBS}/defaults"
  chmod +x "${STUBS}/defaults"
  # the Transmission blocklist URL is checked before it is written: keep that off the network
  : | gzip -c > "${TMP}/blocklist.gz"
  UNDO_ENV=( TRANSMISSION_BLOCKLIST_URL="file://${TMP}/blocklist.gz" )
}

# Settings that differ from what the script wants, of different types, to be restored later

seed_defaults () {
  printf '%s\n' \
    "com.apple.dock|tilesize|integer|48" \
    "com.apple.finder|ShowPathbar|boolean|0" \
    "com.apple.screencapture|type|string|jpg" \
    "com.apple.dock|autohide-time-modifier|float|0.25" \
    "com.apple.screencapture|location|string|it's \"quoted\" here" >> "${DEFAULTS_DB}"
}

journal_lines () {
  grep -c -v -E '^(#|UNDONE|$)' "${H}/.ussuri/defaults.journal" 2> /dev/null || print 0
}

# Source the script as an interactive login shell would and report the update hint's state. -i because the
# hint is only for interactive shells. The remote the check fetches is a stub curl serving ${TMP}/remote-script

hint_state () {
  env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "hook=${+precmd_functions[(r)show_update_hint]}"' zsh "${SCRIPT}" 2> /dev/null
}

# A curl that logs its calls and serves a script with the given version (optionally slowly, or garbage)

make_hint_remote () {
  local version="$1"
  if [[ "${version}" == garbage ]]; then
    print -r -- "<html>not found</html>" > "${TMP}/remote-script"
  else
    printf '%s\n' '#!/usr/bin/env zsh' '#' "# Version: ${version}" '#' > "${TMP}/remote-script"
  fi
  # Only the hint's own request (curl -fsS -m 15 URL) gets the script or the delay: applying the defaults
  # also uses curl, to check the Transmission blocklist URL, and that must neither wait nor be counted
  stub curl "echo \"curl \$*\" >> ${LOG}; if [ \"\$1\" = -fsS ]; then [ -n \"\${CURL_DELAY}\" ] && sleep \${CURL_DELAY}; cat ${TMP}/remote-script; fi; exit 0"
}

# Wait (up to five seconds) for the background check to write its answer

wait_for_latest () {
  local i
  for i in {1..25}; do
    [[ -f "${H}/.ussuri/update.latest" ]] && return 0
    sleep 0.2
  done
  return 1
}

# Run the script as a login shell with a p10k config like the shipped one (a single line prompt) and a p10k
# that logs what it is told, and report what the layout ended up as

layout_state () {
  cat > "${H}/.p10k.zsh" << EOF
typeset -g POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=( os_icon dir vcs )
typeset -g POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=( status time context )
typeset -g POWERLEVEL9K_CONTEXT_{DEFAULT,SUDO}_CONTENT_EXPANSION=
p10k () { print -r -- "p10k \$*" >> ${LOG}; }
EOF
  : > "${LOG}"
  env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" \
    zsh -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "left=${POWERLEVEL9K_LEFT_PROMPT_ELEMENTS[*]} | right=${POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS[*]} | context=${POWERLEVEL9K_CONTEXT_DEFAULT_CONTENT_EXPANSION:-hidden}"' zsh "${SCRIPT}"
}

# Tests

test_syntax () {
  zsh -n "${SRC}" && ok "script parses" || bad "script parses"
  check "stub brew is what runs, not the real one" "$( env -i PATH="${TEST_PATH_PREFIX}${STUBS}:/usr/bin:/bin" sh -c 'command -v brew' )" "${STUBS}/brew"
}

test_version_numbering () {
  # tests/version.zsh checks the header, README and CHANGELOG against the numbering standard (single digits, newest first)
  local out rc
  out=$( zsh "${ROOT}/tests/version.zsh" 2>&1 ); rc=$?
  check "the version follows the numbering standard (tests/version.zsh)" "${rc}" "0"
  if (( rc )); then
    print -r -- "${out}" | grep FAIL | sed 's/^/        /'
  fi
  # tests/version-increment.zsh checks the newest version is the one after the release before it (2.5.2 -> 2.5.3, not 2.6.0)
  out=$( zsh "${ROOT}/tests/version-increment.zsh" 2>&1 ); rc=$?
  check "the newest version is the next one after the last release (tests/version-increment.zsh)" "${rc}" "0"
  if (( rc )); then
    print -r -- "${out}" | grep FAIL | sed 's/^/        /'
  fi
}

test_version () {
  new_home
  check "--version prints only the version" "$( run --version 2>&1 )" "$( grep -m1 '^# Version:' "${SRC}" | awk '{print $3}' )"
}

test_dryrun_is_dry () {
  new_home
  run --dryrun > /dev/null 2>&1
  check "--dryrun writes no defaults" "$( calls 'defaults write' )" "0"
  check "--dryrun leaves no lock" "$( [[ -e "${H}/.ussuri.lock" ]] && echo yes || echo no )" "no"
  run --help > /dev/null 2>&1
  run --version > /dev/null 2>&1
  check "--help/--version write no defaults" "$( calls 'defaults write' )" "0"
  check "--help/--version leave no lock" "$( [[ -e "${H}/.ussuri.lock" ]] && echo yes || echo no )" "no"
}

test_no_stray_files () {
  new_home
  rm -rf "${H}/.ussuri"
  local before after
  before=$( ls "${ROOT}" | tr '\n' ' ' )
  ( cd "${ROOT}" && run --dryrun > /dev/null 2>&1 )
  after=$( ls "${ROOT}" | tr '\n' ' ' )
  check "files/ is not unpacked into the current directory" "${after}" "${before}"
}

test_locking () {
  new_home
  mkdir "${H}/.ussuri.lock"
  run --defaults > /dev/null 2>&1
  check "a held lock blocks changes" "$( calls 'defaults write' )" "0"
  touch -t "$( date -v-20M +%Y%m%d%H%M 2> /dev/null || date -d '20 minutes ago' +%Y%m%d%H%M )" "${H}/.ussuri.lock"
  run --defaults > /dev/null 2>&1
  check "a stale lock is taken over" "$( [[ $( calls 'defaults write' ) -gt 0 ]] && echo yes || echo no )" "yes"
  check "and released afterwards" "$( [[ -e "${H}/.ussuri.lock" ]] && echo no || echo yes )" "yes"
  mkdir "${H}/.ussuri.lock"; : > "${LOG}"
  run --defaults --force > /dev/null 2>&1
  check "--force clears a live lock" "$( [[ $( calls 'defaults write' ) -gt 0 ]] && echo yes || echo no )" "yes"
  rm -rf "${H}/.ussuri.lock"; touch "${H}/.ussuri.lock"; : > "${LOG}"
  run --defaults > /dev/null 2>&1
  check "an old-style lock file is honoured" "$( calls 'defaults write' )" "0"
}

test_switch_values_are_not_switches () {
  new_home
  run --dryrun -S install > /dev/null 2>&1
  check "-S install does not trigger --install" "$( [[ -e "${H}/.zshrc" ]] && echo yes || echo no )" "no"
}

test_defaults_stamp () {
  new_home
  run > /dev/null 2>&1
  check "first login applies defaults" "$( [[ $( calls 'defaults write' ) -gt 0 ]] && echo yes || echo no )" "yes"
  check "and writes a stamp" "$( [[ -f "${H}/.ussuri/defaults.stamp" ]] && echo yes || echo no )" "yes"
  : > "${LOG}"
  run > /dev/null 2>&1
  check "next login does not read a single default" "$( calls 'defaults' )" "0"
  run -D > /dev/null 2>&1
  check "-D forces a reapply" "$( [[ $( calls 'defaults read' ) -gt 0 ]] && echo yes || echo no )" "yes"
}

test_hostile_paths () {
  # A home directory with spaces, quotes and a command substitution in its name must be treated as
  # plain text, never executed
  HOME_NAME="ho me's \$(touch ${TMP}/pwned) \`touch ${TMP}/pwned2\` (x)"
  new_home
  rm -f "${TMP}/pwned" "${TMP}/pwned2"
  print -r -- "# old zshrc" > "${H}/.zshrc"
  run --defaults > /dev/null 2>&1
  run --install > /dev/null 2>&1
  check "nothing in the path was executed" "$( [[ -e "${TMP}/pwned" || -e "${TMP}/pwned2" ]] && echo executed || echo safe )" "safe"
  check "defaults were still applied" "$( [[ $( calls 'defaults write' ) -gt 0 ]] && echo yes || echo no )" "yes"
  check "and the stamp landed in the right place" "$( [[ -f "${H}/.ussuri/defaults.stamp" ]] && echo yes || echo no )" "yes"
  check "--install copied the script to .zshrc" "$( grep -c '^# Version:' "${H}/.zshrc" )" "1"
  unset HOME_NAME
}

test_arguments () {
  new_home
  local out rc
  out=$( run_limited -g 2>&1 ); rc=$?
  check "a switch missing its value ends (no endless loop)" "$( [[ ${rc} -ne 142 && ${rc} -ne 14 ]] && echo ended || echo hung )" "ended"
  check "and is reported as an error" "$( [[ ${rc} -ne 0 ]] && echo error || echo ok )" "error"
  out=$( run_limited --no-such-switch 2>&1 ); rc=$?
  check "an unknown switch prints usage" "$( print -r -- "${out}" | grep -c 'Usage:' )" "1"
  out=$( run_limited stray-argument 2>&1 )
  check "a stray argument prints usage" "$( print -r -- "${out}" | grep -c 'Usage:' )" "1"
  check "long and short forms are equivalent" "$( run --verbose --dryrun --noenv 2>&1 | grep -c 'Running without executing' )" "$( run -v -t -N 2>&1 | grep -c 'Running without executing' )"
  check "short switches can be bundled (-vt)" "$( run -vt 2>&1 | grep -c 'Running without executing' )" "1"
  out=$( run -S "ALL=(ALL) --build" -t -v 2>&1 )
  check "a value that looks like a switch is a value" "$( print -r -- "${out}" | grep -c 'SUDOERS_ENTRY.*--build' )" "0"
  check "switch order is kept (-A then -n)" "$( run -A -n --dryrun --verbose 2>&1 | grep -c 'Usage' )" "0"
  check "--gopath sets GOPATH" "$( mkdir -p "${H}/mygo"; run -g "${H}/mygo" -t -v 2>&1 | grep -c 'GOPATH' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
}

test_installers_and_clones () {
  new_home
  # Functions under test, with the helpers they rely on
  load_function fetch_url
  load_function sha256_of
  load_function notice_message
  load_function fetch_and_run
  load_function git_clone
  handle_output () { :; }
  local dir="${TMP}/inst" marker="${TMP}/ran" good bad
  mkdir -p "${dir}"
  print -r -- 'echo "$@" > '"${marker}" > "${dir}/install.sh"
  good=$( shasum -a 256 "${dir}/install.sh" 2> /dev/null || sha256sum "${dir}/install.sh" )
  good="${good%% *}"
  bad="0000000000000000000000000000000000000000000000000000000000000000"
  rm -f "${marker}"
  fetch_and_run "file://${dir}/install.sh" "${good}" -d /somewhere > /dev/null 2>&1
  check "a pinned installer with the right checksum runs, with its arguments" "$( cat "${marker}" 2> /dev/null )" "-d /somewhere"
  rm -f "${marker}"
  fetch_and_run "file://${dir}/install.sh" "${bad}" > /dev/null 2>&1
  check "a checksum mismatch is refused" "$( [[ -e "${marker}" ]] && echo ran || echo refused )" "refused"
  rm -f "${marker}"
  fetch_and_run "file://${dir}/install.sh" "" > /dev/null 2>&1
  check "an unpinned installer still runs" "$( [[ -e "${marker}" ]] && echo ran || echo refused )" "ran"
  fetch_and_run "file://${dir}/missing.sh" "" > /dev/null 2>&1
  check "a failed download is an error, nothing is run" "$?" "1"
  check "the unpinned installer is announced" "$( fetch_and_run "file://${dir}/install.sh" "" 2>&1 | grep -c 'not pinned' )" "1"
  check "nothing is piped into a shell any more" "$( grep -c -E '\| *(ba)?sh\b|bash -c .*curl' "${SRC}" )" "0"

  # git clones: default is unchanged, a ref pins the checkout
  local repo="${TMP}/repo"
  git init -q "${repo}" && git -C "${repo}" config user.email t@t && git -C "${repo}" config user.name t
  print one > "${repo}/f"; git -C "${repo}" add f; git -C "${repo}" commit -qm one; git -C "${repo}" tag v1
  print two > "${repo}/f"; git -C "${repo}" commit -qam two
  git_clone "file://${repo}" "${TMP}/c1" "" > /dev/null 2>&1
  check "clone without a ref is the latest" "$( cat "${TMP}/c1/f" )" "two"
  git_clone "file://${repo}" "${TMP}/c2" "v1" > /dev/null 2>&1
  check "clone with a ref is pinned to it" "$( cat "${TMP}/c2/f" )" "one"
  git_clone "file://${repo}" "${TMP}/c3" "" 1 > /dev/null 2>&1
  check "clone with a depth is shallow" "$( git -C "${TMP}/c3" rev-list --count HEAD )" "1"
}

test_guards () {
  load_function have_lock
  load_function is_osx
  load_function is_linux
  HOLD_LOCK="true";  have_lock && ok "have_lock when the lock is held" || bad "have_lock when the lock is held"
  HOLD_LOCK="false"; have_lock && bad "no lock" || ok "no lock"
  OS_NAME="Darwin";    is_osx && ! is_linux && ok "Darwin is OS X only" || bad "Darwin is OS X only"
  OS_NAME="Linux";     is_linux && ! is_osx && ok "Linux is Linux only" || bad "Linux is Linux only"
  OS_NAME="GNU/Linux"; is_linux && ok "GNU/Linux (before it is tidied up) is Linux" || bad "GNU/Linux is Linux"
  unset HOLD_LOCK OS_NAME

  # copy_support_files only copies when both ends exist, so tar can never unpack in the wrong place
  load_function copy_support_files
  execute_command () { print -r -- "$1" >> "${TMP}/copy.log"; }
  : > "${TMP}/copy.log"
  SCRIPT_DIR="${ROOT}"; WORK_DIR="${TMP}/nowhere"
  copy_support_files
  check "no copy when the work directory does not exist" "$( wc -l < "${TMP}/copy.log" | tr -d ' ' )" "0"
  mkdir -p "${WORK_DIR}/files"
  copy_support_files
  check "copies the files when both exist" "$( grep -c 'tar -cpf' "${TMP}/copy.log" )" "1"
  check "and the changelog, when the script has one next to it" "$( grep -c 'CHANGELOG.md' "${TMP}/copy.log" )" "1"
  SCRIPT_DIR="/usr/bin"; : > "${TMP}/copy.log"
  copy_support_files
  check "never copies from /usr/bin" "$( wc -l < "${TMP}/copy.log" | tr -d ' ' )" "0"
  unset SCRIPT_DIR WORK_DIR
  unfunction execute_command
}

test_init_cache_strips_forks () {
  new_home
  run > /dev/null 2>&1
  local cache
  cache=( "${H}"/.ussuri/cache/*pyenv* )
  check "pyenv's bash PATH-dedupe fork is left out of the cache" "$( grep -c 'bash --norc' "${cache[1]}" )" "0"
  check "the rest of the pyenv init is kept" "$( grep -c 'PYENV_SHELL' "${cache[1]}" )" "1"
}

test_zinit_turbo () {
  new_home
  local out
  out=$( run --dryrun --verbose --zinit 2>&1 )
  check "turbo plugin list is the default" "$( print -r -- "${out}" | grep -c 'ZINIT_FILE.*zinit-turbo.zsh' )" "1"
  out=$( EXTRA_ENV=( ZINIT_TURBO=false ); run --dryrun --verbose --zinit 2>&1 )
  check "ZINIT_TURBO=false uses the original list" "$( print -r -- "${out}" | grep -c 'ZINIT_FILE.*/zinit/zinit.zsh' )" "1"
  # Both lists must load the same plugins and snippets, in the same order
  local eager turbo
  eager=$( grep -o 'zinit \(light\|snippet\) [^ ;]*' "${ROOT}/files/zinit/zinit.zsh" | grep -v powerlevel10k | tr '\n' ',' )
  turbo=$( grep -o 'zinit \(light\|snippet\) [^ ;]*' "${ROOT}/files/zinit/zinit-turbo.zsh" | grep -v powerlevel10k | tr '\n' ',' )
  check "turbo loads the same plugins as the eager list, in the same order" "${turbo}" "${eager}"
  check "the prompt is not deferred" "$( grep -c 'wait.*powerlevel10k' "${ROOT}/files/zinit/zinit-turbo.zsh" )" "0"
}

test_zinit_file_missing () {
  new_home
  rm -f "${H}/.ussuri/files/zinit/zinit-turbo.zsh"
  local out
  out=$( run --zinit --dryrun --verbose 2>&1 )
  check "an install without the turbo file falls back to the original list" "$( print -r -- "${out}" | grep -c "source.*zinit/zinit.zsh\|Executing: *zinit light zsh-users/zsh-syntax-highlighting" | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  check "and does not run the (missing) turbo list" "$( print -r -- "${out}" | grep -c 'wait lucid' )" "0"
  # With the repo next to the script, only the one missing file is copied, and a list you have edited is left alone
  mkdir -p "${TMP}/files"; cp -R "${ROOT}/files/"* "${TMP}/files/"
  print -r -- "# my own edited list" > "${H}/.ussuri/files/zinit/zinit.zsh"
  run --zinit > /dev/null 2>&1
  check "the missing turbo file is copied from next to the script" "$( [[ -f "${H}/.ussuri/files/zinit/zinit-turbo.zsh" ]] && echo yes || echo no )" "yes"
  check "an edited list is not overwritten" "$( head -1 "${H}/.ussuri/files/zinit/zinit.zsh" )" "# my own edited list"
  rm -rf "${TMP}/files"
}

test_doctor () {
  healthy_home
  local out rc before after
  before=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  out=$( run --doctor 2>&1 ); rc=$?
  after=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  check "a healthy install has no failures" "$( print -r -- "${out}" | grep -c 'FAIL' )" "0"
  check "and exits 0" "${rc}" "0"
  check "the summary is printed" "$( print -r -- "${out}" | grep -c -E '[0-9]+ ok, [0-9]+ warning' )" "1"
  check "it changes nothing in the home directory" "${after}" "${before}"
  check "and writes no defaults" "$( calls 'defaults write' )" "0"
  check "and leaves no lock" "$( [[ -e "${H}/.ussuri.lock" ]] && echo yes || echo no )" "no"
  check "--doctor works through its long and short forms" "$( run -x 2>&1 | grep -c -E '[0-9]+ ok, ' )" "1"

  # A broken install is reported, and the doctor does not repair it as a side effect
  rm -rf "${H}/.ussuri/files"
  out=$( run --doctor 2>&1 ); rc=$?
  check "missing support files is a failure" "$( print -r -- "${out}" | grep -c 'FAIL.*files' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  check "and the exit status says so" "$( [[ ${rc} -ne 0 ]] && echo nonzero || echo zero )" "nonzero"
  check "the doctor did not recreate them" "$( [[ -d "${H}/.ussuri/files" ]] && echo recreated || echo still-missing )" "still-missing"
}

test_doctor_warnings () {
  healthy_home
  local out
  rm -f "${H}/Library/Fonts/"*
  out=$( run --doctor 2>&1 )
  check "a missing Nerd Font is a warning" "$( print -r -- "${out}" | grep -c 'warn.*[Ff]ont' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  healthy_home
  local i
  for i in 01 02 03 04 05 06 07 08 09 10 11 12; do : > "${H}/.ussuri/.zshrc.${i}_01_2026_00_00_00"; done
  out=$( run --doctor 2>&1 )
  check "piled up .zshrc backups are a warning" "$( print -r -- "${out}" | grep -c 'warn.*12.*backup' )" "1"
  healthy_home
  print -r -- "# Version: 0.0.1" > "${H}/.zshrc"
  out=$( run --doctor 2>&1 )
  check "an out of date ~/.zshrc is a warning" "$( print -r -- "${out}" | grep -c 'warn.*0.0.1' )" "1"
  healthy_home
  mkdir "${H}/.ussuri.lock"
  out=$( run --doctor 2>&1 )
  check "a held lock is a warning" "$( print -r -- "${out}" | grep -c 'warn.*lock' )" "1"
  healthy_home
  rm -rf "${H}/.rbenv"
  out=$( run --doctor 2>&1 )
  check "a missing component is reported" "$( print -r -- "${out}" | grep -c 'rbenv' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  healthy_home
  out=$( EXTRA_ENV=( PATH_ADD=1 ); run --doctor 2>&1 )
  check "the report names the OS" "$( print -r -- "${out}" | head -1 | grep -c 'doctor' )" "1"
}

test_config () {
  new_home
  local cfg="${H}/.ussuri/config" out
  check "no config file is fine" "$( run --help 2>&1 | grep -c 'Build sources.*false' )" "1"
  print -r -- 'DO_BUILD=true' > "${cfg}"
  check "a setting in the config changes the default" "$( run --help 2>&1 | grep -c 'Build sources.*true' )" "1"
  print -r -- 'GO_HOME=/somewhere/go' > "${cfg}"
  check "including settings the script assigns itself (GO_HOME)" "$( run --help 2>&1 | grep -c 'Set GOPATH.*/somewhere/go' )" "1"
  print -r -- 'ZSH_THEME=from-config' > "${cfg}"
  check "the config beats the built in default" "$( run --help 2>&1 | grep -c 'from-config' )" "1"
  check "a command line switch beats the config" "$( run -Z from-switch --help 2>&1 | grep -c 'from-switch' )" "1"
  print -r -- 'DO_CACHE_INIT=false' > "${cfg}"
  run > /dev/null 2>&1
  check "behaviour settings work on a login run (init cache off)" "$( nfiles "${H}/.ussuri/cache/*" )" "0"
  rm -f "${cfg}"
  print -r -- 'ZSH_THEME=from-elsewhere' > "${TMP}/other.conf"
  check "USSURI_CONFIG points at another file" "$( EXTRA_ENV=( USSURI_CONFIG="${TMP}/other.conf" ); run --help 2>&1 | grep -c 'from-elsewhere' )" "1"
  print -r -- 'if [ then' > "${cfg}"
  out=$( run --version 2>&1 )
  check "a broken config does not stop the script" "$( print -r -- "${out}" | tail -1 )" "$( grep -m1 '^# Version:' "${SRC}" | awk '{print $3}' )"
}

test_config_command () {
  new_home
  local cfg="${H}/.ussuri/config" out
  rm -f "${cfg}"
  run --config --dryrun > /dev/null 2>&1
  check "--config --dryrun creates nothing" "$( [[ -e "${cfg}" ]] && echo created || echo not-created )" "not-created"
  out=$( run --config 2>&1 )
  check "--config creates the template" "$( [[ -f "${cfg}" ]] && echo yes || echo no )" "yes"
  check "and says where it is" "$( print -r -- "${out}" | grep -c "${cfg}" | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  check "the template is valid zsh" "$( zsh -n "${cfg}" && echo valid || echo invalid )" "valid"
  check "and changes nothing until you uncomment something" "$( grep -c -v -E '^[[:space:]]*(#|$)' "${cfg}" )" "0"
  print -r -- "DO_BUILD=true" >> "${cfg}"
  run --config > /dev/null 2>&1
  check "running it again does not overwrite your config" "$( grep -c 'DO_BUILD=true' "${cfg}" )" "1"
  check "the shipped long and short switches are the same" "$( run -k 2>&1 | grep -c 'exists' )" "1"
}

test_config_set () {
  new_home
  local cfg="${H}/.ussuri/config" out
  rm -f "${cfg}"
  run --set PROMPT_TOP_ELEMENTS "context os_icon" --dryrun > /dev/null 2>&1
  check "--set --dryrun writes nothing" "$( [[ -e "${cfg}" ]] && echo created || echo not-created )" "not-created"
  out=$( run --set PROMPT_TOP_ELEMENTS "context os_icon" 2>&1 )
  check "--set creates the config from the template" "$( grep -c 'Behaviour' "${cfg}" )" "1"
  check "and saves the value quoted" "$( grep -c "^PROMPT_TOP_ELEMENTS='context os_icon'\$" "${cfg}" )" "1"
  check "under the commented example, so its explanation stays" "$( grep -A1 '^#PROMPT_TOP_ELEMENTS=' "${cfg}" | grep -c '^PROMPT_TOP_ELEMENTS=' )" "1"
  check "the config is still valid zsh" "$( zsh -n "${cfg}" && echo valid || echo invalid )" "valid"
  check "and the next run reads it" "$( run --get PROMPT_TOP_ELEMENTS 2>&1 )" "PROMPT_TOP_ELEMENTS=context\\ os_icon  (config: ${cfg})"
  check "it says it applies to new shells" "$( print -r -- "${out}" | grep -c 'applies to new shells' )" "1"
  check "and how to get one in this window" "$( print -r -- "${out}" | grep -c 'run exec zsh' )" "1"
  run --set PROMPT_TOP_ELEMENTS context > /dev/null 2>&1
  check "setting it again replaces the line" "$( grep -c '^PROMPT_TOP_ELEMENTS=' "${cfg}" )" "1"
  check "with the new value" "$( grep '^PROMPT_TOP_ELEMENTS=' "${cfg}" )" "PROMPT_TOP_ELEMENTS=context"
  run --set PROMPT_TWO_LINE=false > /dev/null 2>&1
  check "NAME=VALUE works too" "$( grep -c '^PROMPT_TWO_LINE=false$' "${cfg}" )" "1"
  run --set PROMPT_ENGINE none --set DO_VERBOSE false > /dev/null 2>&1
  check "several in one run" "$( grep -c -E '^(PROMPT_ENGINE=none|DO_VERBOSE=false)$' "${cfg}" )" "2"
  check "one backup of the config from before" "$( nfiles "${H}/.ussuri/config.*" | awk '{print ($1 >= 1) ? "yes" : "no"}' )" "yes"
  check "no temporary file is left" "$( nfiles "${cfg}.tmp.*" )" "0"
  run --unset PROMPT_TWO_LINE > /dev/null 2>&1
  check "--unset removes the line" "$( grep -c '^PROMPT_TWO_LINE=' "${cfg}" )" "0"
  check "and leaves the others" "$( grep -c '^PROMPT_TOP_ELEMENTS=context$' "${cfg}" )" "1"
  check "and the commented example" "$( grep -c '^#PROMPT_TWO_LINE=' "${cfg}" )" "1"
  out=$( run --unset PROMPT_TWO_LINE 2>&1 )
  check "unsetting what is not set says so" "$( print -r -- "${out}" | grep -c 'is not set' )" "1"
}

test_config_set_safety () {
  new_home
  local cfg="${H}/.ussuri/config" out marker="${TMP}/injected"
  rm -f "${cfg}" "${marker}"
  out=$( run --set PROMPT_TOP_ELEMENTS 'x$(touch '"${marker}"')`touch '"${marker}"'`;touch '"${marker}"'' 2>&1 )
  run --get PROMPT_TOP_ELEMENTS > /dev/null 2>&1
  check "a value with shell syntax in it is never run" "$( [[ -e "${marker}" ]] && echo run || echo safe )" "safe"
  check "it is read back as it was typed" "$( run --get PROMPT_TOP_ELEMENTS 2>&1 | grep -c 'touch' )" "1"
  out=$( run --set 'NOT_A_SETTING' x 2>&1 ); check "an unknown name is refused" "$?" "1"
  check "with a reason" "$( print -r -- "${out}" | grep -c 'not a setting ussuri knows' )" "1"
  run --set NOT_A_SETTING x > /dev/null 2>&1
  check "and not written" "$( grep -c 'NOT_A_SETTING' "${cfg}" 2> /dev/null )" "0"
  run --force --set MY_OWN_SETTING x > /dev/null 2>&1
  check "--force allows another upper case name" "$( grep -c '^MY_OWN_SETTING=x$' "${cfg}" )" "1"
  out=$( run --set 'lower' x 2>&1 ); check "a name that is not upper case is refused even with --force" "$( print -r -- "${out}" | grep -c 'not a setting name' )" "1"
  out=$( run --set DO_VERBOSE maybe 2>&1 ); check "true/false settings refuse other values" "$( print -r -- "${out}" | grep -c 'true or false' )" "1"
  out=$( run --set PROMPT_ENGINE ohmyposh 2>&1 ); check "the prompt engine is checked" "$( print -r -- "${out}" | grep -c 'p10k, posh or none' )" "1"
  out=$( run --set PROMPT_TOP_ELEMENTS 2>&1 ); check "a name with no value is refused" "$( print -r -- "${out}" | grep -c 'needs a name and a value' )" "1"
  out=$( run --set PROMPT_TOP_ELEMENTS $'a\nb' 2>&1 ); check "a line break is refused" "$( print -r -- "${out}" | grep -c 'line break' )" "1"
  run --set PROMPT_TOP_ELEMENTS "-x -y" > /dev/null 2>&1
  check "a value that looks like a switch is a value" "$( grep -c "^PROMPT_TOP_ELEMENTS='-x -y'\$" "${cfg}" )" "1"
  print -r -- "# my notes" > "${cfg}"
  print -r -- "DO_BUILD=true" >> "${cfg}"
  run --set PROMPT_TWO_LINE false > /dev/null 2>&1
  check "your own lines and comments are kept" "$( grep -c -E '^(# my notes|DO_BUILD=true)$' "${cfg}" )" "2"
  check "and a setting not in the file is added at the end" "$( tail -1 "${cfg}" )" "PROMPT_TWO_LINE=false"
  chmod 600 "${cfg}"
  run --set DO_VERBOSE false > /dev/null 2>&1
  check "the file keeps its permissions" "$( ls -l "${cfg}" | cut -c1-10 )" "-rw-------"
  local before=$( cat "${cfg}" )
  mkdir -p "${H}/.ussuri.lock"
  out=$( run --set DO_VERBOSE true 2>&1 ); check "it does not write while another run holds the lock" "$( print -r -- "${out}" | grep -c 'holds the lock' )" "1"
  check "and the config is untouched" "$( cat "${cfg}" )" "${before}"
  rmdir "${H}/.ussuri.lock" 2> /dev/null
}

test_config_get_after_set () {
  # --get in the same run as --set shows the new value (the file is what counts, not the copy read at start)
  new_home
  local cfg="${H}/.ussuri/config" out
  rm -f "${cfg}"
  run --set PROMPT_TOP_ELEMENTS first > /dev/null 2>&1
  out=$( run --set PROMPT_TOP_ELEMENTS second --get PROMPT_TOP_ELEMENTS 2>&1 )
  check "--get after --set in one run shows the value just saved" "$( print -r -- "${out}" | grep -c "^PROMPT_TOP_ELEMENTS=second  (config: ${cfg})\$" )" "1"
  out=$( run --get PROMPT_TOP_ELEMENTS --set PROMPT_TOP_ELEMENTS third 2>&1 )
  check "and the order on the command line does not matter" "$( print -r -- "${out}" | grep -c "^PROMPT_TOP_ELEMENTS=third  (config: ${cfg})\$" )" "1"
  out=$( run --set PROMPT_TOP_ELEMENTS 'a b' --get PROMPT_TOP_ELEMENTS 2>&1 )
  check "a value with a space is shown as it is saved, quoted the shell way" "$( print -r -- "${out}" | grep -c "^PROMPT_TOP_ELEMENTS=a\\\\ b  (config" )" "1"
  out=$( run --unset PROMPT_TOP_ELEMENTS --get PROMPT_TOP_ELEMENTS 2>&1 )
  check "after --unset in the same run, --get says the line is gone and new shells use the default" "$( print -r -- "${out}" | grep -c "^PROMPT_TOP_ELEMENTS=a\\\\ b  (removed from the config by this run: new shells use the default)\$" )" "1"
}

test_config_tilde_value () {
  # A ~ path is saved bare so zsh expands it when the config is read; the value --get shows is the expanded one
  new_home
  local cfg="${H}/.ussuri/config" out
  rm -f "${cfg}"
  run --set PROMPT_TOP_ELEMENTS '~/bin' > /dev/null 2>&1
  check "a ~ path is saved without quotes" "$( grep -c '^PROMPT_TOP_ELEMENTS=~/bin$' "${cfg}" )" "1"
  check "sourcing the config gives the home directory" "$( env -i HOME="${H}" zsh -f -c "source ${(q)cfg}; print -r -- \"\$PROMPT_TOP_ELEMENTS\"" )" "${H}/bin"
  out=$( run --get PROMPT_TOP_ELEMENTS 2>&1 )
  check "--get shows the expanded path" "$( print -r -- "${out}" | grep -c "^PROMPT_TOP_ELEMENTS=${H}/bin  (config: ${cfg})\$" )" "1"
  run --set PROMPT_TOP_ELEMENTS '~' > /dev/null 2>&1
  check "a bare ~ is the home directory" "$( env -i HOME="${H}" zsh -f -c "source ${(q)cfg}; print -r -- \"\$PROMPT_TOP_ELEMENTS\"" )" "${H}"
  run --set PROMPT_TOP_ELEMENTS '~/my dir' > /dev/null 2>&1
  check "a ~ path with a space stays quoted, so it is literal text after the ~" "$( env -i HOME="${H}" zsh -f -c "source ${(q)cfg}; print -r -- \"\$PROMPT_TOP_ELEMENTS\"" )" "~/my dir"
  run --set PROMPT_TOP_ELEMENTS 'x~/bin' > /dev/null 2>&1
  check "a ~ that is not at the start is not expanded" "$( env -i HOME="${H}" zsh -f -c "source ${(q)cfg}; print -r -- \"\$PROMPT_TOP_ELEMENTS\"" )" "x~/bin"
  run --set PROMPT_TOP_ELEMENTS '~user/x' > /dev/null 2>&1
  check "~user is kept as text (only ~ and ~/ are expanded)" "$( env -i HOME="${H}" zsh -f -c "source ${(q)cfg}; print -r -- \"\$PROMPT_TOP_ELEMENTS\"" )" "~user/x"
  check "and the file is still valid zsh" "$( zsh -n "${cfg}" && echo valid || echo invalid )" "valid"
}

test_config_get_dryrun () {
  # --dryrun writes nothing, but --get in the same run shows the value the run would save, not the file as it is
  new_home
  local cfg="${H}/.ussuri/config" out before
  rm -f "${cfg}"
  run --set PROMPT_TOP_ELEMENTS first > /dev/null 2>&1
  before=$( cat "${cfg}" )
  out=$( run --dryrun --set PROMPT_TOP_ELEMENTS second --get PROMPT_TOP_ELEMENTS 2>&1 )
  check "a dry run --set then --get shows the value it would save" "$( print -r -- "${out}" | grep -c "^PROMPT_TOP_ELEMENTS=second  (config: ${cfg})\$" )" "1"
  check "and the config is not changed" "$( cat "${cfg}" )" "${before}"
  out=$( run --dryrun --unset PROMPT_TOP_ELEMENTS --get PROMPT_TOP_ELEMENTS 2>&1 )
  check "a dry run --unset says the line would be removed" "$( print -r -- "${out}" | grep -c 'would be removed from the config by this run' )" "1"
  check "and it is still there" "$( cat "${cfg}" )" "${before}"
  rm -f "${H}/.ussuri/config"
  out=$( run --dryrun --set PROMPT_TOP_ELEMENTS third --get PROMPT_TOP_ELEMENTS 2>&1 )
  check "with no config file, a dry run shows the value it would save in the new one" "$( print -r -- "${out}" | grep -c "^PROMPT_TOP_ELEMENTS=third  (config: ${cfg})\$" )" "1"
  check "and creates no file" "$( [[ -e "${cfg}" ]] && echo created || echo none )" "none"
  out=$( run --dryrun -M work --set ZSH_THEME x --get ZSH_THEME 2>&1 )
  check "a dry run into a profile that has no file yet shows that file's value" "$( print -r -- "${out}" | grep -c "^ZSH_THEME=x  (config: ${H}/.ussuri/profiles/work/local.config)\$" )" "1"
  check "and writes no profile file" "$( [[ -e "${H}/.ussuri/profiles/work/local.config" ]] && echo created || echo none )" "none"
}

test_config_get () {
  new_home
  local cfg="${H}/.ussuri/config" out
  rm -f "${cfg}"
  out=$( run --get PROMPT_TOP_ELEMENTS 2>&1 )
  check "--get on a setting nobody has set shows its default" "$( print -r -- "${out}" | grep -c 'PROMPT_TOP_ELEMENTS=context\\ os_version\\ cpu_arch  (default)' )" "1"
  out=$( EXTRA_ENV=( PROMPT_TOP_ELEMENTS=time ); run --get PROMPT_TOP_ELEMENTS 2>&1 )
  check "from the environment" "$( print -r -- "${out}" | grep -c 'PROMPT_TOP_ELEMENTS=time  (environment)' )" "1"
  print -r -- "PROMPT_TOP_ELEMENTS=os_icon" > "${cfg}"
  out=$( EXTRA_ENV=( PROMPT_TOP_ELEMENTS=time ); run --get PROMPT_TOP_ELEMENTS 2>&1 )
  check "the config wins over the environment, as it does on a login" "$( print -r -- "${out}" | grep -c "PROMPT_TOP_ELEMENTS=os_icon  (config: ${cfg})" )" "1"
  check "--get changes nothing" "$( cat "${cfg}" )" "PROMPT_TOP_ELEMENTS=os_icon"
  check "a bad name is refused" "$( run --get 'lower' > /dev/null 2>&1; echo $? )" "1"
  print -r -- "MY_OWN_SETTING=x" > "${cfg}"
  out=$( run --get 2>&1 )
  check "--get with no name lists the settings" "$( print -r -- "${out}" | grep -c '^PROMPT_TWO_LINE=true  (default)$' )" "1"
  check "including one only the config sets" "$( print -r -- "${out}" | grep -c "^MY_OWN_SETTING=x  (config: ${cfg})$" )" "1"
  check "one line each" "$( print -r -- "${out}" | grep -c -v -E '^[A-Z][A-Z0-9_]*(=.*  \(.*\)| is not set)$' )" "0"
  check "and it changes nothing" "$( cat "${cfg}" )" "MY_OWN_SETTING=x"
  out=$( run --get --dryrun 2>&1 )
  check "a switch after --get is not taken as a name" "$( print -r -- "${out}" | grep -c 'PROMPT_TWO_LINE=true' )" "1"
}

test_config_layers () {
  new_home
  local cfg="${H}/.ussuri/config" prof="${H}/.ussuri/profiles/work/local.config" host="${H}/.ussuri/hosts/mybox/local.config" out
  mkdir -p "${H}/.ussuri/profiles/work" "${H}/.ussuri/hosts/mybox"
  print -r -- 'ZSH_THEME=base' > "${cfg}"
  print -r -- 'ZSH_THEME=work-theme' > "${prof}"
  print -r -- 'ZSH_THEME=host-theme' > "${host}"
  check "no profile: the config alone" "$( run --get ZSH_THEME 2>&1 )" "ZSH_THEME=base  (config: ${cfg})"
  EXTRA_ENV=( PROFILE=work )
  check "a profile's config is read on top of it" "$( run --get ZSH_THEME 2>&1 )" "ZSH_THEME=work-theme  (config: ${prof})"
  EXTRA_ENV=( PROFILE=work MACHINE=mybox )
  check "and the machine's on top of that" "$( run --get ZSH_THEME 2>&1 )" "ZSH_THEME=host-theme  (config: ${host})"
  check "a command line switch still wins over all of them" "$( run -Z from-switch --help 2>&1 | grep -c 'from-switch' )" "1"
  EXTRA_ENV=( PROFILE=other )
  check "a profile with no file is just the config" "$( run --get ZSH_THEME 2>&1 )" "ZSH_THEME=base  (config: ${cfg})"
  print -r -- 'PROFILE=work' > "${cfg}"
  EXTRA_ENV=()
  check "PROFILE in the config picks the profile's file" "$( run --get ZSH_THEME 2>&1 )" "ZSH_THEME=work-theme  (config: ${prof})"
  print -r -- 'ZSH_THEME=base' > "${cfg}"
  EXTRA_ENV=( PROFILE=../escape )
  out=$( run --get ZSH_THEME 2>&1 )
  check "a profile name that could leave the directory is refused" "$( print -r -- "${out}" | grep -c "Ignoring PROFILE" )" "1"
  EXTRA_ENV=()
  # The paths --set writes to are the ones that are read
  load_function local_layer_files
  LOCAL_LAYERS=(); local_layer_files "${H}/.ussuri" config layers; check "'layers' leaves out the every machine file" "${#LOCAL_LAYERS}" "0"
  PROFILE=work MACHINE=mybox; local_layer_files "${H}/.ussuri" config layers
  check "and gives the profile then the machine file" "${LOCAL_LAYERS[*]}" "${prof} ${host}"
  unset PROFILE MACHINE LOCAL_LAYERS
}

test_config_set_layers () {
  new_home
  local cfg="${H}/.ussuri/config" prof="${H}/.ussuri/profiles/work/local.config" host="${H}/.ussuri/hosts/newbox/local.config" out
  print -r -- 'ZSH_THEME=base' > "${cfg}"
  run --set ZSH_THEME work-theme --profile work > /dev/null 2>&1
  check "--set with --profile writes that profile's file" "$( grep -c '^ZSH_THEME=work-theme$' "${prof}" )" "1"
  check "and not the config" "$( cat "${cfg}" )" "ZSH_THEME=base"
  check "a new file starts with a header, not the whole template" "$( grep -c '^# ussuri settings for profile-work' "${prof}" )" "1"
  check "so it is a handful of lines" "$( wc -l < "${prof}" | tr -d ' ' )" "5"
  check "and is valid zsh" "$( zsh -n "${prof}" && echo valid || echo invalid )" "valid"
  run --set DO_VERBOSE true --host newbox > /dev/null 2>&1
  check "--set with --host writes that machine's file" "$( grep -c '^DO_VERBOSE=true$' "${host}" )" "1"
  run --set DO_VERBOSE false --profile work > /dev/null 2>&1
  check "the file is backed up under its own name, not the config's" "$( nfiles "${H}/.ussuri/config-profile-work.*" )" "1"
  check "the config has no backup from that" "$( nfiles "${H}/.ussuri/config.*" )" "0"
  out=$( run --set DO_VERBOSE true --profile work --host newbox 2>&1 ); check "both layers at once is refused" "$( print -r -- "${out}" | grep -c 'choose one' )" "1"
  out=$( run --set DO_VERBOSE true --profile '../x' 2>&1 ); check "a profile name that is not usable is refused" "$( print -r -- "${out}" | grep -c 'not usable' )" "1"
  check "and nothing was written outside" "$( [[ -e "${H}/.ussuri/profiles/../x" || -e "${H}/.ussuri/x" ]] && echo written || echo clean )" "clean"
  run --unset DO_VERBOSE --profile work > /dev/null 2>&1
  check "--unset with --profile removes it from that file" "$( grep -c '^DO_VERBOSE=' "${prof}" )" "0"
  run --set ZSH_THEME x --host newbox --dryrun > /dev/null 2>&1
  check "--dryrun writes nothing to a layer" "$( grep -c 'ZSH_THEME' "${host}" )" "0"
  EXTRA_ENV=( PROFILE=work MACHINE=mybox )
  chmod 666 "${prof}"
  out=$( run --doctor 2>&1 )
  check "--doctor warns about a layer that others can write" "$( print -r -- "${out}" | grep -c 'warn.*local.config is writable by others' )" "1"
  chmod 600 "${prof}"; print -r -- 'if [ then' > "${prof}"
  out=$( run --doctor 2>&1 )
  check "and about one that has a syntax error" "$( print -r -- "${out}" | grep -c 'FAIL.*local.config has a syntax error' )" "1"
  EXTRA_ENV=()
}

test_config_edit () {
  new_home
  local cfg="${H}/.ussuri/config" out ed="${TMP}/editor.sh"
  print -r -- 'ZSH_THEME=base' > "${cfg}"
  print -r -- '#!/bin/sh' > "${ed}"; print -r -- 'echo "DO_VERBOSE=true" >> "$1"' >> "${ed}"; chmod +x "${ed}"
  out=$( EXTRA_ENV=( EDITOR="${ed}" ); run --edit 2>&1 )
  check "--edit keeps a valid edit" "$( grep -c '^DO_VERBOSE=true$' "${cfg}" )" "1"
  check "and says it applies to new shells" "$( print -r -- "${out}" | grep -c 'applies to new shells' )" "1"
  check "the file from before is backed up" "$( nfiles "${H}/.ussuri/config.*" )" "1"
  check "no temporary copy is left" "$( nfiles "${cfg}.edit.*" )" "0"
  print -r -- '#!/bin/sh' > "${ed}"; print -r -- 'echo "NOT_A_SETTING=1" >> "$1"' >> "${ed}"
  out=$( EXTRA_ENV=( EDITOR="${ed}" ); run --edit 2>&1 )
  check "a name ussuri does not list is noted, but kept" "$( print -r -- "${out}" | grep -c 'NOT_A_SETTING is not a setting' )" "1"
  check "and is in the file" "$( grep -c '^NOT_A_SETTING=1$' "${cfg}" )" "1"
  print -r -- '#!/bin/sh' > "${ed}"; print -r -- 'echo "if [ then" >> "$1"' >> "${ed}"
  local before=$( cat "${cfg}" )
  out=$( EXTRA_ENV=( EDITOR="${ed}" ); run --edit 2>&1 ); local rc=$?
  check "an edit with a syntax error is refused" "${rc}" "1"
  check "the config is untouched" "$( cat "${cfg}" )" "${before}"
  check "and the edit is kept to fix" "$( grep -c 'if \[ then' "${cfg}.rejected" )" "1"
  print -r -- '#!/bin/sh' > "${ed}"; print -r -- 'true' >> "${ed}"
  out=$( EXTRA_ENV=( EDITOR="${ed}" ); run --edit 2>&1 )
  check "an editor that changes nothing changes nothing" "$( print -r -- "${out}" | grep -c 'No changes' )" "1"
  print -r -- '#!/bin/sh' > "${ed}"; print -r -- 'echo "$@" > '"${TMP}"'/editor.args' >> "${ed}"
  EXTRA_ENV=( VISUAL="${ed} -w" EDITOR=unused ); run --edit > /dev/null 2>&1
  check "\$VISUAL beats \$EDITOR, and its arguments are kept" "$( cut -d' ' -f1 "${TMP}/editor.args" )" "-w"
  EXTRA_ENV=( EDITOR="${ed}" ); run --edit --dryrun > /dev/null 2>&1
  check "--edit --dryrun leaves the config alone" "$( cat "${cfg}" )" "${before}"
  rm -f "${cfg}"
  print -r -- '#!/bin/sh' > "${ed}"; print -r -- 'echo "DO_VERBOSE=true" >> "$1"' >> "${ed}"
  EXTRA_ENV=( EDITOR="${ed}" ); run --edit > /dev/null 2>&1
  check "with no config the editor starts from the template" "$( grep -c 'Behaviour' "${cfg}" )" "1"
  EXTRA_ENV=( EDITOR="${ed}" ); run --edit --profile work > /dev/null 2>&1
  check "--edit --profile edits that profile's file" "$( grep -c '^DO_VERBOSE=true$' "${H}/.ussuri/profiles/work/local.config" )" "1"
  EXTRA_ENV=()
}

test_completion () {
  local file="${ROOT}/files/completions/_ussuri" names short
  check "the completion is valid zsh" "$( zsh -n "${file}" && echo valid || echo invalid )" "valid"
  # The settings it offers are the ones in the config template
  names=$( sed -n '/^print_config_template () {/,/^CONFIG$/p' "${SRC}" | grep -o -E '^#?[A-Z][A-Z0-9_]*=' | tr -d '#=' | sort -u | tr '\n' ' ' )
  check "it lists the settings in the config template, no more and no fewer" "$( sed -n '/^  names=($/,/^  )$/p' "${file}" | grep -E '^    [A-Z]' | tr -d ' ' | sort -u | tr '\n' ' ' )" "${names}"
  check "and the true/false ones" "$( grep -E '^    [A-Z_|0-9]+\) compadd true false' "${file}" | tr -d ' )' | sed 's/compadd.*//' | tr '|' '\n' | sort | tr '\n' ' ' )" "$( sed -n '/^print_config_template () {/,/^CONFIG$/p' "${SRC}" | grep -E '^#?[A-Z][A-Z0-9_]*=(true|false)( |$)' | grep -o -E '^#?[A-Z][A-Z0-9_]*' | tr -d '#' | sort -u | tr '\n' ' ' )"
  # Every switch the script takes is offered
  local missing=""
  for short in ${(k)LONG_SWITCHES}; do :; done
  for long in $( sed -n '/typeset -A LONG_SWITCHES=(/,/^    )/p' "${SRC}" | grep -o -E -- '--[a-z0-9-]+' | sort -u ); do
    grep -q -F -e "${long}" "${file}" || missing+="${long} "
  done
  check "every long switch of the script is in it" "${missing}" ""
  # And it works when used: tab on a prefix
  if command -v python3 > /dev/null; then
    local dir="${TMP}/comp"
    mkdir -p "${dir}"
    complete_line () {
      python3 - "${ROOT}/files/completions" "$1" <<'PY'
import os, pty, sys, time, select, re
d, line = sys.argv[1], sys.argv[2]
pid, fd = pty.fork()
if pid == 0:
    os.environ.update(TERM="dumb", HOME=os.environ.get("TMPDIR", "/tmp"))
    os.execvp("zsh", ["zsh", "-f", "-i"])
buf = b""
def pump(t):
    global buf
    end = time.time() + t
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], 0.1)
        if r:
            try: buf += os.read(fd, 65536)
            except OSError: return
def send(c, t):
    os.write(fd, c.encode()); pump(t)
pump(1)
send("fpath=( %s $fpath ); PS1='> '; autoload -Uz compinit && compinit -u -d /dev/null; zstyle ':completion:*' menu no; unsetopt list_ambiguous; compdef _ussuri ussuri.zsh\n" % d, 2)
buf = b""
send(line + "\t", 1.5)
send("\x03", 0.3)
txt = re.sub(rb"\x1b\[[0-9;?]*[a-zA-Z]", b"", buf).decode(errors="replace")
print(" ".join([l for l in txt.replace("\r", "\n").splitlines() if l.strip()][:3]))
os.write(fd, b"exit\n")
PY
    }
    check "tab completes a switch: --set becomes --set (--se is shared with --selftest now)" "$( complete_line 'ussuri.zsh --set' | grep -c 'ussuri.zsh --set' )" "1"
    check "and --sel completes to --selftest" "$( complete_line 'ussuri.zsh --sel' | grep -c 'ussuri.zsh --selftest' )" "1"
    check "tab offers the settings after --set" "$( complete_line 'ussuri.zsh --set PROMPT_T' | grep -c 'PROMPT_TWO_LINE' )" "1"
    check "tab offers true and false for a true/false setting" "$( complete_line 'ussuri.zsh --set PROMPT_TWO_LINE ' | grep -c 'false  *true\|true  *false' )" "1"
    check "and the engines for PROMPT_ENGINE" "$( complete_line 'ussuri.zsh --set PROMPT_ENGINE ' | grep -c 'posh' )" "1"
  fi
}

test_completion_on_the_fpath () {
  new_home
  local out
  load_function add_completions_dir
  local WORK_DIR="${H}/.ussuri" saved=( ${fpath} )
  add_completions_dir
  check "the completions directory is put on the fpath" "${fpath[1]}" "${H}/.ussuri/files/completions"
  add_completions_dir
  check "once, however often it runs" "$( print -l ${fpath} | grep -c -F "${H}/.ussuri/files/completions" )" "1"
  fpath=( ${saved} )
  WORK_DIR="${H}/nowhere"; add_completions_dir
  check "nothing is added when there is no such directory" "${fpath[1]}" "${saved[1]}"
  fpath=( ${saved} )
  check "a login copies it with the other support files" "$( [[ -f "${H}/.ussuri/files/completions/_ussuri" ]] && echo yes || echo no )" "yes"
}

adopt_home () {
  layered_home
  AF="${H}/.ussuri/files/packages"
  # zzz-extra is installed (a leaf) but in no list, other-app is an installed cask and example/tap an added tap that are not either
  { sed 's#.*/##' "${ROOT}/files/packages/macos.brew"; print -r -- "font-fira-code-nerd-font"; print -r -- "zzz-extra"; } > "${TMP}/installed.txt"
  printf '%s\n' zzz-extra git > "${TMP}/leaves.txt"
  print -r -- "other-app" > "${TMP}/casks.txt"
  print -r -- "example/tap" > "${TMP}/taps.txt"
  print -r -- "wanted-app" > "${AF}/local.cask"
  : > "${LOG}"
}

test_drift_adopt () {
  adopt_home
  local out rc before after
  before=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  out=$( run --drift packages --adopt --dryrun 2>&1 )
  after=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  check "--adopt --dryrun says what it would add" "$( print -r -- "${out}" | grep -c -E "Would add to .*local.(brew|cask|tap): (zzz-extra|other-app|example/tap)" )" "3"
  check "and changes nothing" "${after}" "${before}"
  out=$( run --drift packages --adopt 2>&1 ); rc=$?
  check "without a terminal or --yes it refuses, as it can't ask" "${rc}" "1"
  check "and says why" "$( print -r -- "${out}" | grep -c 'needs a terminal' )" "1"
  check "and writes nothing" "$( [[ -e "${AF}/local.brew" ]] && echo written || echo none )" "none"
  out=$( run --drift packages --adopt --yes 2>&1 ); rc=$?
  check "--yes adds the formula to local.brew" "$( grep -c '^zzz-extra$' "${AF}/local.brew" )" "1"
  check "the cask to local.cask" "$( grep -c '^other-app$' "${AF}/local.cask" )" "1"
  check "the tap to local.tap" "$( grep -c '^example/tap$' "${AF}/local.tap" )" "1"
  check "what was in the list is kept" "$( grep -c '^wanted-app$' "${AF}/local.cask" )" "1"
  check "with a line saying where the rest came from" "$( grep -c '^# added by ussuri --drift --adopt' "${AF}/local.cask" )" "1"
  check "the list from before is backed up" "$( nfiles "${H}/.ussuri/packages-cask.*" )" "1"
  check "no temporary file is left" "$( nfiles "${AF}/local.*.tmp.*" )" "0"
  check "it says how many it added" "$( print -r -- "${out}" | grep -c '3 added' )" "1"
  out=$( run --drift packages 2>&1 )
  check "after that --drift no longer calls them extras" "$( print -r -- "${out}" | grep -c 'but not in your lists' )" "0"
  out=$( run --drift packages --adopt --yes 2>&1 )
  check "adopting again finds nothing to add" "$( print -r -- "${out}" | grep -c 'Nothing to adopt' )" "1"
  check "and does not duplicate a line" "$( grep -c '^zzz-extra$' "${AF}/local.brew" )" "1"
  check "the lists still read as zsh-free plain lines, one name each" "$( grep -v -E '^#' "${AF}/local.brew" | wc -l | tr -d ' ' )" "1"
}

test_drift_adopt_layers () {
  adopt_home
  run --drift packages --adopt --yes --profile work > /dev/null 2>&1
  check "--profile adds to that profile's list" "$( grep -c '^zzz-extra$' "${AF}/profiles/work/local.brew" )" "1"
  check "and not the common one" "$( [[ -e "${AF}/local.brew" ]] && echo written || echo none )" "none"
  adopt_home
  run --drift packages --adopt --yes --host newbox > /dev/null 2>&1
  check "--host adds to that machine's list, which it makes" "$( grep -c '^zzz-extra$' "${AF}/hosts/newbox/local.brew" )" "1"
  adopt_home
  local out
  out=$( run --drift packages --adopt --yes --profile work --host box 2>&1 ); check "both at once is refused" "$( print -r -- "${out}" | grep -c 'choose one' )" "1"
  out=$( run --drift settings --adopt --yes 2>&1 ); check "--adopt is for packages" "$( print -r -- "${out}" | grep -c 'for packages' )" "1"
  out=$( run --adopt 2>&1 ); check "--adopt alone is refused" "$( print -r -- "${out}" | grep -c -- '--adopt goes with --drift' )" "1"
}

test_drift_adopt_asks () {
  command -v python3 > /dev/null || return
  adopt_home
  local out
  out=$( run_on_tty n --drift packages --adopt 2>&1 )
  check "answering n to every question adds nothing" "$( [[ -e "${AF}/local.brew" ]] && echo written || echo none )" "none"
  check "and it asked about each" "$( print -r -- "${out}" | grep -c 'Add .* to local' )" "3"
  adopt_home
  run_on_tty y --drift packages --adopt > /dev/null 2>&1
  check "answering y adds them" "$( grep -c '^zzz-extra$' "${AF}/local.brew" )" "1"
  adopt_home
  out=$( run_on_tty a --drift packages --adopt 2>&1 )
  check "answering a adds it and all that are left, without asking again" "$( print -r -- "${out}" | grep -c 'Add .* to local' )" "1"
  check "and they are all added" "$( cat "${AF}"/local.brew "${AF}"/local.cask "${AF}"/local.tap 2> /dev/null | grep -c -E '^(zzz-extra|other-app|example/tap)$' )" "3"
  adopt_home
  run_on_tty q --drift packages --adopt > /dev/null 2>&1
  check "answering q stops and adds nothing" "$( [[ -e "${AF}/local.brew" ]] && echo written || echo none )" "none"
}

test_doctor_fix () {
  healthy_home
  local cfg="${H}/.ussuri/config" out rc before after
  print -r -- 'ZSH_THEME=good' > "${cfg}"
  run --set ZSH_THEME better > /dev/null 2>&1
  # Break things: a syntax error in the config (it has a good backup from the line above), loose permissions, a stale temp file, no p10k config
  print -r -- 'if [ then' > "${cfg}"; chmod 666 "${cfg}"
  print -r -- stale > "${cfg}.tmp.123"; touch -t 202001010000 "${cfg}.tmp.123"
  print -r -- fresh > "${cfg}.tmp.456"
  rm -f "${H}/.p10k.zsh"
  before=$( cd "${H}" && find . -type f | sort | xargs ls -l 2> /dev/null | md5 2> /dev/null || find . -type f | sort | md5sum )
  out=$( run --doctor 2>&1 ); rc=$?
  after=$( cd "${H}" && find . -type f | sort | xargs ls -l 2> /dev/null | md5 2> /dev/null || find . -type f | sort | md5sum )
  check "--doctor alone changes nothing" "${after}" "${before}"
  check "and says some of it can be repaired" "$( print -r -- "${out}" | grep -c 'can be repaired safely' )" "1"
  check "a syntax error is a failure" "${rc}" "1"
  out=$( run --doctor --fix --dryrun 2>&1 )
  after=$( cd "${H}" && find . -type f | sort | xargs ls -l 2> /dev/null | md5 2> /dev/null || find . -type f | sort | md5sum )
  check "--fix --dryrun changes nothing" "${after}" "${before}"
  check "but lists what it would do" "$( print -r -- "${out}" | grep -c '^  would ' )" "4"
  out=$( run --doctor --fix 2>&1 ); rc=$?
  check "--fix puts back the newest valid backup" "$( cat "${cfg}" )" "ZSH_THEME=good"
  check "keeping the broken one" "$( grep -c 'if \[ then' "${cfg}.broken" )" "1"
  check "makes the config not writable by others" "$( ls -l "${cfg}" | cut -c9 )" "-"
  check "removes a stale temp file" "$( [[ -e "${cfg}.tmp.123" ]] && echo there || echo gone )" "gone"
  check "but not one that may still be in use" "$( [[ -e "${cfg}.tmp.456" ]] && echo there || echo gone )" "there"
  check "copies a missing p10k config" "$( [[ -f "${H}/.p10k.zsh" ]] && echo yes || echo no )" "yes"
  check "says what it fixed" "$( print -r -- "${out}" | grep -c '^  fixed ' )" "4"
  check "and the failure is gone, so the exit status is 0" "${rc}" "0"
  check "the totals are updated" "$( print -r -- "${out}" | tail -1 | grep -c ' 0 failures' )" "1"
  out=$( run --doctor --fix 2>&1 )
  check "a second --fix has nothing left to repair, bar the fresh temp file" "$( print -r -- "${out}" | grep -c '^  fixed ' )" "0"
  out=$( run --fix 2>&1 ); check "--fix alone is refused" "$( print -r -- "${out}" | grep -c -- '--fix goes with --doctor' )" "1"
}

test_backup_pruning_keeps_other_files () {
  new_home
  local cfg="${H}/.ussuri/config" n
  print -r -- 'ZSH_THEME=x' > "${cfg}"
  print -r -- 'edit to fix' > "${cfg}.rejected"
  print -r -- 'broken' > "${cfg}.broken"
  for n in 01 02 03 04 05 06 07 08 09 10 11 12; do
    print -r -- "old ${n}" > "${H}/.ussuri/config.${n}_01_2026_00_00_00"
    touch -t 2026010${n:1}0000 "${H}/.ussuri/config.${n}_01_2026_00_00_00" 2> /dev/null
  done
  run --set DO_VERBOSE true > /dev/null 2>&1
  check "only the newest ten backups are kept" "$( nfiles "${H}/.ussuri/config.[0-9][0-9]_[0-9][0-9]_[0-9][0-9][0-9][0-9]_*" )" "10"
  check "a rejected edit beside the config is not counted as one, or removed" "$( cat "${cfg}.rejected" )" "edit to fix"
  check "nor a broken copy" "$( cat "${cfg}.broken" )" "broken"
}

test_doctor_fix_without_backup () {
  healthy_home
  local cfg="${H}/.ussuri/config" out rc
  print -r -- 'if [ then' > "${cfg}"
  out=$( run --doctor --fix 2>&1 ); rc=$?
  check "a broken config with no valid backup is not touched" "$( cat "${cfg}" )" "if [ then"
  check "it is not offered as a repair" "$( print -r -- "${out}" | grep -c 'put the newest valid backup' )" "0"
  check "and is still a failure" "${rc}" "1"
  print -r -- 'if [ also broken' > "${H}/.ussuri/config.01_01_2026_00_00_00"
  out=$( run --doctor --fix 2>&1 )
  check "a backup that is itself broken is not used" "$( print -r -- "${out}" | grep -c 'put the newest valid backup' )" "0"
  print -r -- 'ZSH_THEME=old' > "${H}/.ussuri/config.02_01_2026_00_00_00"; touch -t 202601010000 "${H}/.ussuri/config.01_01_2026_00_00_00"; touch -t 202601020000 "${H}/.ussuri/config.02_01_2026_00_00_00"
  run --doctor --fix > /dev/null 2>&1
  check "the newest valid one is" "$( cat "${cfg}" )" "ZSH_THEME=old"
}

test_doctor_fix_layers () {
  healthy_home
  local prof="${H}/.ussuri/profiles/work/local.config" out
  mkdir -p "${H}/.ussuri/profiles/work"
  print -r -- 'ZSH_THEME=work' > "${prof}"
  EXTRA_ENV=( PROFILE=work )
  run --set ZSH_THEME better --profile work > /dev/null 2>&1
  print -r -- 'if [ then' > "${prof}"; chmod 666 "${prof}"
  out=$( run --doctor --fix 2>&1 )
  check "a broken profile file is put back from its own backups" "$( grep -c '^ZSH_THEME=work$' "${prof}" )" "1"
  check "and made not writable by others" "$( ls -l "${prof}" | cut -c9 )" "-"
  EXTRA_ENV=()
}

# Wrappers that log every call to the ordinary utilities and then run the real one (the way startup cost is
# measured: "no forks on a login" means none of these start). A subshell, $(...) or a builtin is not an
# external command and does not show up here, which is the point: only the processes that cost time do

make_spies () {
  SPY="${TMP}/spy"
  SPYLOG="${TMP}/spy.log"
  rm -rf "${SPY}"; mkdir -p "${SPY}"; : > "${SPYLOG}"
  local f name
  local -A seen
  local -a made
  # Every executable in the standard directories, not a list of the usual ones (a utility missing from a list would
  # run unseen). The first of a name wins, as it does on PATH
  for f in /usr/bin/*(N-*) /bin/*(N-*) /usr/sbin/*(N-*) /sbin/*(N-*); do
    name="${f:t}"
    # zsh is the shell that runs the login itself, so it is not a utility the login starts
    (( ${+seen[${name}]} )) && continue
    [[ "${name}" == zsh ]] && continue
    seen[${name}]=1
    print -r -- "#!/bin/sh" > "${SPY}/${name}"
    print -r -- "echo \"${name} \$*\" >> ${SPYLOG}" >> "${SPY}/${name}"
    print -r -- "exec ${f} \"\$@\"" >> "${SPY}/${name}"
    made+=( "${SPY}/${name}" )
  done
  chmod +x "${made[@]}"
}

test_login_starts_no_processes () {
  healthy_home
  make_spies
  # The first logins do the one off work (caches, stamps), so the quiet one is the third
  run > /dev/null 2>&1
  run > /dev/null 2>&1
  : > "${SPYLOG}"
  TEST_PATH_PREFIX="${SPY}:" run > /dev/null 2>&1
  check "a steady state login starts none of the ordinary utilities" "$( cat "${SPYLOG}" )" ""
  # The spies have teeth: the same wrappers see a utility that is run
  : > "${SPYLOG}"
  PATH="${SPY}:${PATH}" date > /dev/null
  check "(and they log a utility when one is run)" "$( cat "${SPYLOG}" | cut -d' ' -f1 )" "date"
  # And a login that has work to do (nothing cached or stamped yet) does start some, which is what the stamps and caches avoid
  healthy_home
  rm -f "${H}/.ussuri/defaults.stamp"
  : > "${SPYLOG}"
  TEST_PATH_PREFIX="${SPY}:" run > /dev/null 2>&1
  check "a login with work to do (nothing stamped yet) does start some" "$( [[ -s "${SPYLOG}" ]] && echo yes || echo no )" "yes"
  TEST_PATH_PREFIX=""
}

test_linux_login_starts_no_processes () {
  new_home
  make_spies
  print -r -- 'ID=ubuntu' > "${TMP}/os-release"; print -r -- 'ID_LIKE=debian' >> "${TMP}/os-release"
  EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" )
  mkdir -p "${H}/.ussuri/nerd-fonts"
  run > /dev/null 2>&1
  run > /dev/null 2>&1
  : > "${SPYLOG}"
  TEST_PATH_PREFIX="${SPY}:" run > /dev/null 2>&1
  check "a steady state Linux login starts none either" "$( cat "${SPYLOG}" )" ""
  EXTRA_ENV=()
  TEST_PATH_PREFIX=""
}

test_timing () {
  healthy_home
  local out
  out=$( run --timing 2>&1 )
  check "--timing prints the report" "$( print -r -- "${out}" | grep -c '^Startup timing' )" "1"
  check "with a line for each step of the login that ran" "$( print -r -- "${out}" | grep -c -E '^  (defaults|zinit|pyenv|rbenv|p10k|ldflags|pkgconfig|cppflags) +[0-9]+\.[0-9]$' )" "8"
  check "and what the steps do not cover" "$( print -r -- "${out}" | grep -c -E '^  everything else +[0-9]+\.[0-9]$' )" "1"
  check "and the total" "$( print -r -- "${out}" | grep -c -E '^  total +[0-9]+\.[0-9]$' )" "1"
  check "and the slowest step" "$( print -r -- "${out}" | grep -c -E '^Slowest: [a-z0-9 ,-]+ \([0-9]+\.[0-9] ms\)$' )" "1"
  check "the steps and the rest add up to the total (the zinit detail below it is part of a step, not extra)" "$( print -r -- "${out}" | awk '/^Slowest/ {exit} /^  total/ {t=$2} /^  [a-z]/ && !/total/ {s+=$NF} END {d=s-t; if (d<0) d=-d; print (d < 0.6) ? "yes" : "no"}' )" "yes"
  check "before the steps, the pieces of the start: config, functions, arguments, defaults" "$( print -r -- "${out}" | grep -c -E '^  (config files|defining functions|arguments|set_defaults|history, completion dir) +[0-9]+\.[0-9]$' )" "5"
  check "inside the zinit step, each line of the plugin lists, slowest first" "$( print -r -- "${out}" | grep -c '^Inside the zinit step' ):$( print -r -- "${out}" | awk '/^Inside the zinit step/ {f=1; next} /all the lines/ {f=0} f && /^  [A-Za-z].* [0-9]+\.[0-9]$/ {n++} END {print n+0}' )" "1:8"
  check "and what is left of the step: all the lines, and zinit starting" "$( print -r -- "${out}" | grep -c -E '^  (all the lines|zinit starting, reading the lists) +-?[0-9]+\.[0-9]$' )" "2"
  check "the marks cost nothing on a normal login (no report, no per line timing)" "$( run 2>&1 | grep -c -E 'Inside the zinit step|config files' )" "0"
  check "nothing is timed on a normal login" "$( run 2>&1 | grep -c 'Startup timing' )" "0"
  check "--timing --dryrun works too" "$( run --timing --dryrun 2>&1 | grep -c '^Startup timing' )" "1"
  check "the short switch is the same" "$( run -j 2>&1 | grep -c '^Startup timing' )" "1"
  # phase on its own: the call and its status, and the time only when asked for
  load_function phase
  local result
  result=$( DO_TIMING=false; TIMING_NAMES=(); f () { print -r -- "ran $*"; return 3 }; phase step f a b; print -r -- "rc=$? timed=${#TIMING_NAMES}" )
  check "phase just runs the command, with its arguments and its status, when not timing" "${result}" "ran a b
rc=3 timed=0"
  result=$( zmodload zsh/datetime; DO_TIMING=true; TIMING_NAMES=(); TIMING_SECONDS=(); f () { return 4 }; phase step f; print -r -- "rc=$? timed=${#TIMING_NAMES} name=${TIMING_NAMES[1]} seconds=$(( TIMING_SECONDS[1] >= 0 ))" )
  check "and records the step and keeps the status when timing" "${result}" "rc=4 timed=1 name=step seconds=1"
}

test_timing_cache_rebuilds () {
  # A steady login rebuilds no cache, so --timing has no rebuild lines. Once the tool is newer than its
  # cache (an update), the next --timing says so, and the login after that is quiet again.
  healthy_home
  run > /dev/null 2>&1
  run > /dev/null 2>&1
  local out
  out=$( run --timing 2>&1 )
  check "a steady login rebuilds no cache, so --timing reports none" "$( print -r -- "${out}" | grep -c '^Cache rebuilt' )" "0"
  # The name is the command, cut to 120 characters, and the test's temp path makes it long enough to cut "shellenv" off
  local cache=( "${H}"/.ussuri/cache/*_brew-*(N) )
  check "the brew shellenv cache is there to check" "${#cache}" "1"
  touch -t 200001010000 "${cache[1]}"
  out=$( run --timing 2>&1 )
  check "brew newer than its cache: --timing says the cache was rebuilt, and why" "$( print -r -- "${out}" | grep -c -E '^Cache rebuilt: brew is newer than its cache, so its init ran again$' )" "1"
  out=$( run --timing 2>&1 )
  check "and the login after the rebuild is quiet again" "$( print -r -- "${out}" | grep -c '^Cache rebuilt' )" "0"
  check "the rebuild line is not counted as a step (the steps still add up to the total)" "$( print -r -- "${out}" | awk '/^Slowest/ {exit} /^  total/ {t=$2} /^  [a-z]/ && !/total/ {s+=$NF} END {d=s-t; if (d<0) d=-d; print (d < 0.6) ? "yes" : "no"}' )" "yes"
}

test_help_layout () {
  new_home
  local out short missing="" col
  out=$( run --help 2>&1 )
  check "the help has its groups" "$( print -r -- "${out}" | grep -c -E '^(Look, without changing anything|Install, update and undo|Settings|Set up|How it runs|What a login does with no switches)' )" "6"
  # Every short switch the script takes is listed, as '-X, --long' (q, Q and w are --unset, --set and --get inside, with no short form)
  for short in $( sed -n '/zparseopts -D -F -a OPTS --/p' "${SRC}" | sed 's/.*-a OPTS -- //; s/ ||.*//' | tr ' ' '\n' | sed 's/[:+]*$//' | grep -E '^[A-Za-z]$' | grep -v -E '^[qQw]$' ); do
    print -r -- "${out}" | grep -q -E "^  -${short}, --" || missing+="-${short} "
  done
  check "every short switch is in it" "${missing}" ""
  # And every long one, from the script's own table
  missing=""
  for long in $( sed -n '/typeset -A LONG_SWITCHES=(/,/^    )/p' "${SRC}" | grep -o -E -- '--[a-z0-9-]+' | sort -u ); do
    print -r -- "${out}" | grep -q -F -e "${long}" || missing+="${long} "
  done
  # (the alternative long names are in the README, not here)
  check "the main long switch of each is in it" "$( print -r -- "${missing}" | wc -w | tr -d ' ' | awk '{print ($1 <= 22) ? "ok" : "too many missing"}' )" "ok"
  check "--set, --unset and --get have rows, with no short switch" "$( print -r -- "${out}" | grep -c -E '^      --(set NAME VALUE|unset NAME|get \[NAME\])' )" "3"
  # The columns line up: what each switch does starts in one column, and so do the defaults
  col=$( print -r -- "${out}" | grep -E '^  -[A-Za-z], ' | awk '{ print index($0, "  ") }' | head -1 )
  check "what each switch does starts in the same column" "$( print -r -- "${out}" | grep -E '^  (-[A-Za-z],|    )' | sed -E 's/^(  (-[A-Za-z], |    ) *[^ ]+( [^ ]+)*)  +.*/\1/' | awk '{ print length($0) }' | sort -u | wc -l | tr -d ' ' )" "$( print -r -- "${out}" | grep -E '^  (-[A-Za-z],|    )' | sed -E 's/^(  (-[A-Za-z], |    ) *[^ ]+( [^ ]+)*)  +.*/\1/' | awk '{ print length($0) }' | sort -u | wc -l | tr -d ' ' )"
  check "the defaults all start in one column" "$( print -r -- "${out}" | grep '(default: ' | awk '{ print index($0, "(default: ") }' | sort -u | wc -l | tr -d ' ' )" "1"
  check "no line has trailing spaces" "$( print -r -- "${out}" | grep -c ' $' )" "0"
  check "no line is wider than 110 columns apart from those with long values" "$( print -r -- "${out}" | awk 'length($0) > 110 && !/\(default: /' | wc -l | tr -d ' ' )" "0"
  check "a switch with a default shows it" "$( print -r -- "${out}" | grep -c -E '^  -b, --build +Build sources +\(default: false\)$' )" "1"
  check "the summary of a login is a two column list" "$( print -r -- "${out}" | grep -c -E '^  (Build|Fonts check|Plugin manager|Start directory) {2,}[a-z]+' )" "4"
  check "--help changes nothing" "$( [[ -e "${H}/.ussuri.lock" ]] && echo lock || echo none )" "none"
}

test_readme_usage_is_the_help () {
  new_home
  local readme help
  # The README's usage block is the script's own output, with the home directory as ~ and the machine as laptop
  readme=$( awk '/^## Usage$/ {f=1; next} f && /^```$/ {n++; next} f && n==1 {print} n==2 {exit}' "${ROOT}/README.md" )
  help=$( EXTRA_ENV=( MACHINE=laptop ); cd "${ROOT}" && env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:/usr/bin:/bin:/usr/sbin:/sbin" "${TEST_OS_ENV[@]}" MACHINE=laptop zsh "${SRC}" --help 2>&1 | tail -n +2 | sed "s#${H}#~#g; s#^Usage: .*ussuri.zsh#Usage: ./ussuri.zsh#" )
  check "the README has a usage block" "$( print -r -- "${readme}" | grep -c '^Usage: ' )" "1"
  check "it has a row for every group" "$( print -r -- "${readme}" | grep -c -E '^(Look, without changing anything|Install, update and undo|Set up|How it runs)$' )" "4"
  check "and is the output of --help, word for word" "${readme}" "${help}"
}

test_doctor_config () {
  healthy_home
  local cfg="${H}/.ussuri/config" out
  out=$( run --doctor 2>&1 )
  check "doctor is fine with no config" "$( print -r -- "${out}" | grep -c 'FAIL' )" "0"
  print -r -- 'DO_BUILD=true' > "${cfg}"; chmod 600 "${cfg}"
  out=$( run --doctor 2>&1 )
  check "doctor reports a good config" "$( print -r -- "${out}" | grep -c 'ok.*config' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  print -r -- 'if [ then' > "${cfg}"
  out=$( run --doctor 2>&1 )
  check "doctor fails a config with a syntax error" "$( print -r -- "${out}" | grep -c 'FAIL.*config' )" "1"
  print -r -- 'DO_BUILD=true' > "${cfg}"; chmod 666 "${cfg}"
  out=$( run --doctor 2>&1 )
  check "doctor warns about a config anyone can write (it is executed)" "$( print -r -- "${out}" | grep -c 'warn.*writable' )" "1"
}

test_dotfiles_layers () {
  new_home; make_dotfiles
  EXTRA_ENV=( DOTFILES_HOST=box )
  run -L -M work > /dev/null 2>&1
  check "the profile overrides common" "$( cat "${H}/.gitconfig" )" "work gitconfig"
  check "the host overrides common, in a subdirectory" "$( cat "${H}/.config/app/conf" )" "box app"
  check "a host only file is linked" "$( cat "${H}/.hostonly" )" "only on box"
  check "they are symlinks into the dotfiles directory" "$( [[ -L "${H}/.gitconfig" && "$( readlink "${H}/.gitconfig" )" == "${H}/.ussuri/dotfiles/profiles/work/.gitconfig" ]] && echo yes || echo no )" "yes"
  check ".DS_Store is not linked" "$( [[ -e "${H}/.DS_Store" || -L "${H}/.DS_Store" ]] && echo linked || echo ignored )" "ignored"
  new_home; make_dotfiles
  EXTRA_ENV=()
  run -L > /dev/null 2>&1
  check "without a profile or host layer, common is used" "$( cat "${H}/.gitconfig" ) / $( cat "${H}/.config/app/conf" )" "common gitconfig / common app"
  new_home; make_dotfiles
  EXTRA_ENV=( DOTFILES_HOST=other )
  run -L > /dev/null 2>&1
  check "another host does not get box's files" "$( [[ -e "${H}/.hostonly" ]] && echo linked || echo absent )" "absent"
  EXTRA_ENV=()
}

test_dotfiles_safety () {
  new_home; make_dotfiles
  EXTRA_ENV=( DOTFILES_HOST=box )
  print -r -- "my precious gitconfig" > "${H}/.gitconfig"
  run -L > /dev/null 2>&1
  local backed
  backed=( "${H}"/.ussuri/dotfile-backups/*/.gitconfig(N) )
  check "an existing file is backed up before it is replaced" "$( cat "${backed[1]}" 2> /dev/null )" "my precious gitconfig"
  check "and then linked" "$( cat "${H}/.gitconfig" )" "common gitconfig"
  local before after
  before=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  run -L > /dev/null 2>&1
  after=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  check "a second run changes nothing (no more backups)" "${after}" "${before}"
  # A link that points somewhere else is replaced, and the old link is kept in the backup
  rm "${H}/.hostonly"; ln -s /nonexistent/elsewhere "${H}/.hostonly"
  run -L > /dev/null 2>&1
  check "a link pointing elsewhere is replaced" "$( cat "${H}/.hostonly" )" "only on box"
  new_home; make_dotfiles
  run -L --dryrun > /dev/null 2>&1
  check "--dryrun changes nothing" "$( [[ -e "${H}/.gitconfig" || -L "${H}/.gitconfig" ]] && echo linked || echo untouched )" "untouched"
  new_home
  run > /dev/null 2>&1
  check "dotfiles are not touched by an ordinary login run" "$( ls "${H}/.ussuri/dotfile-backups" 2> /dev/null | wc -l | tr -d ' ' )" "0"
  new_home; make_dotfiles
  print -r -- "DO_DOTFILES_CHECK=true" > "${H}/.ussuri/config"
  run > /dev/null 2>&1
  check "unless the config turns it on for logins" "$( cat "${H}/.gitconfig" 2> /dev/null )" "common gitconfig"
  EXTRA_ENV=()
}

test_dotfiles_unlink () {
  new_home; make_dotfiles
  EXTRA_ENV=( DOTFILES_HOST=box )
  run -L > /dev/null 2>&1
  ln -s /somewhere/else "${H}/.mine"
  print -r -- "a real file" > "${H}/.real"
  run --unlink > /dev/null 2>&1
  check "--unlink removes the links it made" "$( [[ -L "${H}/.gitconfig" || -L "${H}/.hostonly" ]] && echo left || echo removed )" "removed"
  check "but not other symlinks" "$( [[ -L "${H}/.mine" ]] && echo kept || echo removed )" "kept"
  check "and not real files" "$( cat "${H}/.real" )" "a real file"
  check "the dotfiles themselves are untouched" "$( cat "${H}/.ussuri/dotfiles/common/.gitconfig" )" "common gitconfig"
  EXTRA_ENV=()
}

test_dotfiles_hostile_names () {
  new_home
  local d="${H}/.ussuri/dotfiles/common" cwd="${TMP}/cwd"
  mkdir -p "${d}/dir with space" "${cwd}"
  # The payloads are relative paths, so if one ran it would leave a marker in the directory we run from
  print -r -- "x" > "${d}/dir with space/file \$(touch pwned1)'s \`touch pwned2\`"
  ( cd "${cwd}" && run -L > /dev/null 2>&1 )
  check "odd file names are linked as plain text" "$( ls "${H}/dir with space" | wc -l | tr -d ' ' )" "1"
  check "and nothing in them is executed" "$( [[ -e "${cwd}/pwned1" || -e "${cwd}/pwned2" ]] && echo executed || echo safe )" "safe"
  ( cd "${cwd}" && run --unlink > /dev/null 2>&1 )
  check "and they unlink just as cleanly" "$( ls "${H}/dir with space" 2> /dev/null | wc -l | tr -d ' ' )" "0"
}

test_doctor_dotfiles () {
  healthy_home; make_dotfiles
  local out
  out=$( EXTRA_ENV=( DOTFILES_HOST=box ); run --doctor 2>&1 )
  check "doctor reports dotfiles that are not linked yet" "$( print -r -- "${out}" | grep -c 'warn.*dotfile' )" "1"
  ( EXTRA_ENV=( DOTFILES_HOST=box ); run -L > /dev/null 2>&1 )
  out=$( EXTRA_ENV=( DOTFILES_HOST=box ); run --doctor 2>&1 )
  check "and is happy once they are" "$( print -r -- "${out}" | grep -c 'ok.*dotfiles are linked' )" "1"
  check "with no failures" "$( print -r -- "${out}" | grep -c 'FAIL' )" "0"
  rm -f "${H}/.gitconfig"; print -r -- "mine" > "${H}/.gitconfig"
  out=$( EXTRA_ENV=( DOTFILES_HOST=box ); run --doctor 2>&1 )
  check "doctor flags a real file standing in the way" "$( print -r -- "${out}" | grep -c 'warn.*in the way' )" "1"
}

test_backups_and_rollback () {
  new_home; make_backups
  local out
  out=$( run --backups 2>&1 )
  check "--backups lists newest first" "$( print -r -- "${out}" | grep -E '^ +[0-9]+ ' | awk '{print $1":"$NF}' | tr '\n' ' ' )" "1:.zshrc.03_03_2026_10_00_00 2:.zshrc.02_02_2026_10_00_00 3:.zshrc.01_01_2026_10_00_00 "
  check "with the version of each ussuri backup" "$( print -r -- "${out}" | grep -c '1.2.0' )" "1"
  check "and saying which one is not ussuri" "$( print -r -- "${out}" | grep -E '^ +3 ' | grep -c 'other' )" "1"
  run --rollback --dryrun > /dev/null 2>&1
  check "--rollback --dryrun changes nothing" "$( head -1 "${H}/.zshrc" )" "# Version: 1.4.2"
  run --rollback > /dev/null 2>&1
  check "--rollback restores the newest backup" "$( head -1 "${H}/.zshrc" )" "# Version: 1.2.0"
  check "and keeps what it replaced, so a rollback can be undone" "$( grep -l 'Version: 1.4.2' "${H}"/.ussuri/.zshrc.* 2> /dev/null | wc -l | tr -d ' ' )" "1"
  new_home; make_backups
  run --rollback 3 > /dev/null 2>&1
  check "--rollback N restores that backup" "$( head -1 "${H}/.zshrc" )" "# my original zshrc"
  new_home; make_backups
  run --rollback .zshrc.02_02_2026_10_00_00 > /dev/null 2>&1
  check "--rollback accepts a backup's name" "$( head -1 "${H}/.zshrc" )" "# Version: 1.0.0"
  out=$( run --rollback 9 2>&1 ); local rc=$?
  check "a backup that does not exist is an error, and nothing changes" "$( [[ ${rc} -ne 0 ]] && head -1 "${H}/.zshrc" | grep -c 'Version: 1.0.0' )" "1"
  out=$( run --rollback 1 -v 2>&1 )
  check "a switch after --rollback is still a switch" "$( print -r -- "${out}" | grep -c 'Information' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  new_home
  out=$( run --rollback 2>&1 ); rc=$?
  check "with no backups it says so and fails" "${rc}:$( print -r -- "${out}" | grep -c 'No backups' )" "1:1"
}

test_uninstall () {
  new_home; make_backups
  run --uninstall > /dev/null 2>&1
  check "--uninstall goes back to the .zshrc from before ussuri (skipping newer ussuri ones)" "$( head -1 "${H}/.zshrc" )" "# my original zshrc"
  check "and keeps the ussuri one it replaced" "$( grep -l 'Version: 1.4.2' "${H}"/.ussuri/.zshrc.* 2> /dev/null | wc -l | tr -d ' ' )" "1"
  check "and leaves ~/.ussuri alone" "$( [[ -d "${H}/.ussuri/files" ]] && echo kept || echo removed )" "kept"
  local out; out=$( run --uninstall 2>&1 )
  check "running it again says there is nothing to do" "$( print -r -- "${out}" | grep -c 'not ussuri' )" "1"
  new_home; make_backups
  rm "${H}/.ussuri/.zshrc.01_01_2026_10_00_00"
  run --uninstall > /dev/null 2>&1
  check "if you had no .zshrc before, ussuri's is moved aside" "$( [[ -e "${H}/.zshrc" ]] && echo present || echo gone )" "gone"
  check "and not lost" "$( grep -l 'Version: 1.4.2' "${H}"/.ussuri/.zshrc.* 2> /dev/null | wc -l | tr -d ' ' )" "1"
  new_home; make_backups
  run --uninstall --dryrun > /dev/null 2>&1
  check "--uninstall --dryrun changes nothing" "$( head -1 "${H}/.zshrc" )" "# Version: 1.4.2"
}

test_install_backups_are_unique () {
  new_home
  print -r -- "# one" > "${H}/.zshrc"
  run --install > /dev/null 2>&1
  print -r -- "# two" > "${H}/.zshrc"
  run --install > /dev/null 2>&1
  check "two installs in the same second keep both backups" "$( cat "${H}"/.ussuri/.zshrc.* 2> /dev/null | grep -c '^# \(one\|two\)$' )" "2"
}

test_drift () {
  new_home
  local out rc total
  # The settings at the top level of their functions, plus the Transmission blocklist URL which
  # sits inside an if (and not the one for old OS X versions, which doesn't apply here)
  total=$(( $( grep -c '^  set_osx_default ' "${SRC}" ) + 1 ))
  # Nothing applied yet: every setting differs
  local before after
  before=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  ( cd "${H}" && find . | sort ) > "${TMP}/home.before"
  out=$( run --drift settings 2>&1 ); rc=$?
  after=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  ( cd "${H}" && find . | sort ) > "${TMP}/home.after"
  [[ "${after}" == "${before}" ]] || { print "  (home directory changed:)"; diff "${TMP}/home.before" "${TMP}/home.after" | sed 's/^/    /'; print -r -- "${out}" | head -20 | sed 's/^/    | /' }
  check "with nothing applied every setting is reported" "$( print -r -- "${out}" | grep -c -E '^ +[A-Za-z].* -> ' )" "${total}"
  check "the summary says how many differ, out of how many were checked" "$( print -r -- "${out}" | grep -c -E "^${total} of [0-9]+ settings differ" )" "1"
  check "and the exit status says there is drift" "${rc}" "1"
  check "--drift writes nothing" "$( calls 'defaults write' )" "0"
  check "and changes nothing in the home directory" "${after}" "${before}"
  use_stateful_defaults
  new_home; : > "${LOG}"
  run --defaults > /dev/null 2>&1
  out=$( run --drift settings 2>&1 ); rc=$?
  check "after applying the defaults there is no drift" "${rc}" "0"
  check "and it says so" "$( print -r -- "${out}" | grep -c 'match' )" "1"
  # Change one value, remove another and flip a boolean behind its back
  grep -v '^com.apple.dock|autohide-delay|' "${DEFAULTS_DB}" > "${DEFAULTS_DB}.new"; mv "${DEFAULTS_DB}.new" "${DEFAULTS_DB}"
  sed -i.bak 's/^com.apple.dock|tilesize|.*/com.apple.dock|tilesize|48/; s/^com.apple.finder|ShowPathbar|.*/com.apple.finder|ShowPathbar|0/' "${DEFAULTS_DB}"
  out=$( run --drift settings 2>&1 ); rc=$?
  check "exactly the three changed settings are reported" "$( print -r -- "${out}" | grep -c -E '^ +[A-Za-z].* -> ' )" "3"
  check "a changed value shows what it is and what it should be" "$( print -r -- "${out}" | grep -c -E 'tilesize +48 -> 32' )" "1"
  check "a missing one says it is not set" "$( print -r -- "${out}" | grep -c -E 'autohide-delay +\(not set\) -> 0.2' )" "1"
  check "a boolean is shown as true/false, not 1/0" "$( print -r -- "${out}" | grep -c -E 'ShowPathbar +false -> true' )" "1"
  check "settings are grouped under their domain" "$( print -r -- "${out}" | grep -c -E '^com\.apple\.(dock|finder)$' )" "2"
  check "the exit status is 1" "${rc}" "1"
  out=$( run --drift settings 2>&1 )
  check "it points at the way to fix it" "$( print -r -- "${out}" | grep -c -- '--defaults' )" "1"
  : > "${LOG}"
  run --drift settings > /dev/null 2>&1
  check "drift never writes, even when there is some" "$( calls 'defaults write' )" "0"
  check "and --defaults then fixes exactly those" "$( run --defaults > /dev/null 2>&1; run --drift settings > /dev/null 2>&1; echo $? )" "0"
  use_plain_defaults
}

test_linux_defaults () {
  use_gsettings
  new_home
  local keys out rc
  keys=$( grep -c -E '^  set_linux_default ' "${SRC}" )
  check "the script has a list of GNOME settings" "$( [[ ${keys} -ge 10 ]] && echo yes || echo no )" "yes"
  EXTRA_ENV=( USSURI_OS=linux DBUS_SESSION_BUS_ADDRESS=unix:path=/x )
  # Seed with a wrong value everywhere, except one key that this desktop does not have
  seed_gsettings wrong
  grep -v '^org.gnome.nautilus.preferences|default-folder-viewer|' "${GSETTINGS_DB}" > "${GSETTINGS_DB}.n"; mv "${GSETTINGS_DB}.n" "${GSETTINGS_DB}"
  : > "${LOG}"
  run --defaults > /dev/null 2>&1
  check "--defaults sets every setting that is wrong" "$( calls 'gsettings set' )" "$(( keys - 1 ))"
  check "and skips the one this desktop does not have" "$( grep -c 'gsettings set.*default-folder-viewer' "${LOG}" | awk '{print ($1 > 0) ? "set" : "skipped"}' )" "skipped"
  check "a string setting is passed with its quotes" "$( grep 'button-layout' "${LOG}" | grep -c "'appmenu:minimize,maximize,close'" )" "1"
  check "and a number without its type prefix" "$( grep 'repeat-interval' "${LOG}" | grep -c 'repeat-interval 30$' )" "1"
  check "a stamp is written" "$( [[ -f "${H}/.ussuri/defaults.stamp" ]] && echo yes || echo no )" "yes"
  : > "${LOG}"
  run --defaults > /dev/null 2>&1
  check "applying again changes nothing" "$( calls 'gsettings set' )" "0"
  out=$( run --drift settings 2>&1 ); rc=$?
  check "and there is no drift" "${rc}" "0"
  EXTRA_ENV=()
}

test_linux_defaults_drift () {
  use_gsettings
  new_home
  EXTRA_ENV=( USSURI_OS=linux DBUS_SESSION_BUS_ADDRESS=unix:path=/x )
  seed_gsettings
  sed -i.bak "s/^org.gnome.desktop.peripherals.keyboard|repeat-interval|.*/org.gnome.desktop.peripherals.keyboard|repeat-interval|uint32 99/; s/^org.gtk.Settings.FileChooser|show-hidden|.*/org.gtk.Settings.FileChooser|show-hidden|false/" "${GSETTINGS_DB}"
  : > "${LOG}"
  local out rc
  out=$( run --drift settings 2>&1 ); rc=$?
  check "drift reports the two changed settings" "$( print -r -- "${out}" | grep -c -E '^ +[a-z-]+ +.* -> ' )" "2"
  check "showing actual and expected" "$( print -r -- "${out}" | grep -c -E 'repeat-interval +uint32 99 -> uint32 30' )" "1"
  check "grouped under their schema" "$( print -r -- "${out}" | grep -c -E '^org\.gnome\.desktop\.peripherals\.keyboard$' )" "1"
  check "with exit status 1" "${rc}" "1"
  check "and it writes nothing" "$( calls 'gsettings set' )" "0"
  # Not a GNOME session
  EXTRA_ENV=( USSURI_OS=linux )
  out=$( run --drift settings 2>&1 ); rc=$?
  check "without a desktop session it says so rather than reading nothing" "$( print -r -- "${out}" | grep -c -i 'no desktop session\|not available' )" "1"
  check "with exit status 2" "${rc}" "2"
  : > "${LOG}"
  run --defaults > /dev/null 2>&1
  check "and --defaults does not write to a throwaway settings store" "$( calls 'gsettings set' )" "0"
  EXTRA_ENV=()
}

test_linux_defaults_on_login () {
  use_gsettings
  new_home
  EXTRA_ENV=( USSURI_OS=linux DBUS_SESSION_BUS_ADDRESS=unix:path=/x )
  seed_gsettings
  sed -i.bak "s/^org.gtk.Settings.FileChooser|show-hidden|.*/org.gtk.Settings.FileChooser|show-hidden|false/" "${GSETTINGS_DB}"
  : > "${LOG}"
  run > /dev/null 2>&1
  check "a login run leaves GNOME settings alone by default" "$( calls 'gsettings set' )" "0"
  EXTRA_ENV=( USSURI_OS=linux DBUS_SESSION_BUS_ADDRESS=unix:path=/x DO_GNOME_DEFAULTS=true )
  run > /dev/null 2>&1
  check "DO_GNOME_DEFAULTS=true applies them on login" "$( calls 'gsettings set' )" "1"
  : > "${LOG}"
  run > /dev/null 2>&1
  check "once, then the stamp keeps later logins quiet" "$( calls 'gsettings' )" "0"
  EXTRA_ENV=( USSURI_OS=linux DBUS_SESSION_BUS_ADDRESS=unix:path=/x )
  check "the OS override does not leak into other tests" "$( EXTRA_ENV=(); run --help 2>&1 | grep -c 'Usage' )" "1"
  EXTRA_ENV=()
}

test_package_managers () {
  make_linux_stubs
  local pkg
  # Every manager installs a package from its own list, with its own command
  linux_packages apt ubuntu "" ubuntu.apt
  check "apt: the package index is refreshed once" "$( calls "${SUDO_WORD}apt-get update" )" "1"
  check "apt: a missing package is installed with sudo apt install -y" "$( grep -c '^'"${SUDO_WORD}"'apt install -y ansible$' "${LOG}" )" "1"
  check "apt: an installed one is not" "$( grep -c 'apt install -y git$' "${LOG}" )" "0"
  linux_packages apt linuxmint "ubuntu debian" ubuntu.apt
  check "a Debian derivative (Mint) uses apt" "$( grep -c '^'"${SUDO_WORD}"'apt install -y ansible$' "${LOG}" )" "1"
  linux_packages pacman arch "" arch.pacman
  check "pacman: --needed -S, not -Sy" "$( grep -c '^'"${SUDO_WORD}"'pacman --noconfirm --needed -S ansible$' "${LOG}" )" "1"
  linux_packages pacman manjaro "arch" arch.pacman
  check "an Arch derivative (Manjaro) uses pacman" "$( grep -c '^'"${SUDO_WORD}"'pacman --noconfirm --needed -S ansible$' "${LOG}" )" "1"
  linux_packages dnf fedora "" fedora.dnf
  check "dnf: a missing package is installed with sudo dnf install -y" "$( grep -c '^'"${SUDO_WORD}"'dnf install -y ansible$' "${LOG}" )" "1"
  linux_packages dnf rocky "rhel centos fedora" fedora.dnf
  check "a Red Hat derivative (Rocky) uses dnf" "$( grep -c '^'"${SUDO_WORD}"'dnf install -y ansible$' "${LOG}" )" "1"
  linux_packages apk alpine "" alpine.apk
  check "apk: the index is updated first" "$( grep -n -E '^'"${SUDO_WORD}"'apk (update|add)' "${LOG}" | head -1 | grep -c 'apk update' )" "1"
  check "apk: a missing package is added with sudo apk add" "$( grep -c '^'"${SUDO_WORD}"'apk add ansible$' "${LOG}" )" "1"
  linux_packages nix nixos "" nix.nix
  check "nix: no sudo, installed from nixpkgs" "$( grep -c '^nix profile install nixpkgs#ansible$' "${LOG}" )" "1"
  check "nix: and never run through sudo" "$( grep -c '^sudo.*nix' "${LOG}" )" "0"
  linux_packages nix ubuntu "" nix.nix
  : > "${LOG}"
  new_home; print -r -- "git" > "${H}/.ussuri/nix.list"
  EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" PKG_MANAGER=nix )
  run -P > /dev/null 2>&1
  EXTRA_ENV=()
  check "PKG_MANAGER=nix on Ubuntu uses nix" "$( grep -c '^nix profile install nixpkgs#ansible$' "${LOG}" )" "1"
  # An unsupported distro does nothing, quietly
  linux_packages x opensuse-leap "suse" x
  check "an unsupported distro installs nothing" "$( grep -c -E 'install|add' "${LOG}" )" "0"
}

test_package_lists () {
  local f
  for f in ubuntu.apt arch.pacman endeavouros.pacman fedora.dnf alpine.apk nix.nix; do
    check "files/packages/${f} exists and is not empty" "$( [[ -s "${ROOT}/files/packages/${f}" ]] && echo yes || echo no )" "yes"
  done
  check "package names have no stray spaces or blank lines" "$( grep -c -E '^[[:space:]]*$|[[:space:]]$|^[[:space:]]' "${ROOT}"/files/packages/{fedora.dnf,alpine.apk,nix.nix} | grep -v ':0' | wc -l | tr -d ' ' )" "0"
}

test_installed_list_commands () {
  make_linux_stubs
  local row manager osid like want
  for row in 'apt ubuntu  dpkg' 'pacman arch  pacman' 'dnf fedora  rpm' 'apk alpine  apk' 'nix nixos  nix'; do
    set -- ${=row}
    manager="$1"; osid="$2"; want="$3"
    new_home
    print -r -- "ID=${osid}" > "${TMP}/os-release"
    rm -f "${H}/.ussuri/${manager}.list"
    EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" )
    : > "${LOG}"
    run -P > /dev/null 2>&1
    EXTRA_ENV=()
    check "${manager}: the installed list is built with ${want}" "$( grep -c "^${want} " "${LOG}" | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  done
}

test_nix_list_parsing () {
  new_home
  print -r -- "ID=nixos" > "${TMP}/os-release"
  rm -f "${H}/.ussuri/nix.list"
  # The format nix profile list prints from Nix 2.20
  cat > "${TMP}/nix.new" << 'EOF'
Name:               hello
Flake attribute:    legacyPackages.x86_64-linux.hello
Original flake URL: flake:nixpkgs
Store paths:        /nix/store/abc-hello-2.12

Name:               ripgrep
Flake attribute:    legacyPackages.x86_64-linux.ripgrep
Store paths:        /nix/store/def-ripgrep-14
EOF
  # And the older one
  cat > "${TMP}/nix.old" << 'EOF'
0 flake:nixpkgs#legacyPackages.x86_64-linux.hello github:NixOS/nixpkgs/abc#legacyPackages.x86_64-linux.hello /nix/store/abc-hello-2.12
1 flake:nixpkgs#legacyPackages.x86_64-linux.ripgrep github:NixOS/nixpkgs/abc#legacyPackages.x86_64-linux.ripgrep /nix/store/def-ripgrep-14
EOF
  local fmt
  for fmt in new old; do
    stub nix "echo \"nix \$*\" >> ${LOG}; [ \"\$1 \$2\" = 'profile list' ] && cat ${TMP}/nix.${fmt}; exit 0"
    rm -f "${H}/.ussuri/nix.list"
    EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" )
    run -P > /dev/null 2>&1
    EXTRA_ENV=()
    check "nix profile list (${fmt} format) gives the package names" "$( tr '\n' ' ' < "${H}/.ussuri/nix.list" )" "hello ripgrep "
  done
  stub nix "echo \"nix \$*\" >> ${LOG}; exit 0"
}

test_doctor_package_manager () {
  healthy_home
  print -r -- "ID=fedora" > "${TMP}/os-release"
  local out
  out=$( EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); run --doctor 2>&1 )
  if [[ -x /usr/bin/dnf || -x /bin/dnf ]]; then
    print "  skip  doctor with the package manager missing (this host has dnf)"
  else
    check "doctor fails when the distro's package manager is missing" "$( print -r -- "${out}" | grep -c 'FAIL.*dnf' )" "1"
  fi
  make_linux_stubs
  out=$( EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); run --doctor 2>&1 )
  check "and is happy when it is there" "$( print -r -- "${out}" | grep -c 'ok.*dnf (dnf' )" "1"
  print -r -- "ID=opensuse-leap" > "${TMP}/os-release"
  out=$( EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); run --doctor 2>&1 )
  check "an unsupported distro is a warning, not a failure" "$( print -r -- "${out}" | grep -c "warn.*isn't supported" )" "1"
}

test_tools_switch () {
  new_home; make_tool_installers
  local out rc
  out=$( run -W bogus 2>&1 ); rc=$?
  check "an unknown tool is an error that names the choices" "${rc}:$( print -r -- "${out}" | grep -c 'fnm, rustup, uv, mise or atuin' )" "1:1"
  out=$( run -W 2>&1 ); rc=$?
  check "--tool without a name is an error" "$( [[ ${rc} -ne 0 ]] && echo error || echo ok )" "error"
  EXTRA_ENV=( "${TOOL_ENV[@]}" )
  out=$( run -W uv --dryrun --verbose 2>&1 )
  check "--dryrun shows the install without doing it" "$( print -r -- "${out}" | grep -c 'Executing:.*fetch_and_run.*uv.sh' )" "1"
  check "and runs nothing" "$( grep -c '^installer' "${LOG}" )" "0"
  check "tools are off by default: an ordinary login installs none" "$( run > /dev/null 2>&1; grep -c '^installer' "${LOG}" )" "0"
  EXTRA_ENV=()
}

test_tool_fnm () {
  new_home; make_tool_installers
  EXTRA_ENV=( "${TOOL_ENV[@]}" )
  run -W fnm > /dev/null 2>&1
  check "fnm: the installer gets the install dir and --skip-shell" "$( grep '^installer fnm' "${LOG}" )" "installer fnm --install-dir ${H}/.local/share/fnm --skip-shell"
  check "fnm: its env is set up in the shell" "$( grep -c '^fnm env --use-on-cd --shell zsh' "${LOG}" )" "1"
  : > "${LOG}"
  run -W fnm > /dev/null 2>&1
  check "fnm: once installed it is not installed again" "$( grep -c '^installer' "${LOG}" )" "0"
  check "fnm: but its env is still set up" "$( grep -c '^fnm env' "${LOG}" )" "1"
  : > "${LOG}"
  EXTRA_ENV=( "${TOOL_ENV[@]}" FNM_NODE=22 )
  run -W fnm > /dev/null 2>&1
  check "FNM_NODE installs that Node and makes it the default" "$( grep -E '^fnm (install|default) 22$' "${LOG}" | tr '\n' ',' )" "fnm install 22,fnm default 22,"
  : > "${LOG}"
  run > /dev/null 2>&1
  check "a login does not touch node versions (that is for --tool/--build)" "$( grep -c -E '^fnm (install|default)' "${LOG}" )" "0"
  EXTRA_ENV=()
}

test_tool_rustup () {
  new_home; make_tool_installers
  EXTRA_ENV=( "${TOOL_ENV[@]}" )
  run -W rustup > /dev/null 2>&1
  check "rustup: installed non-interactively, leaving shell files alone" "$( grep '^installer rustup' "${LOG}" )" "installer rustup -y --no-modify-path"
  : > "${LOG}"
  run -W rustup > /dev/null 2>&1
  check "rustup: not installed twice" "$( grep -c '^installer' "${LOG}" )" "0"
  EXTRA_ENV=( "${TOOL_ENV[@]}" RUSTUP_TOOLCHAIN_WANTED=nightly )
  run -W rustup > /dev/null 2>&1
  check "a wanted toolchain is installed and made the default" "$( grep -E '^rustup (toolchain install|default) nightly' "${LOG}" | tr '\n' ',' )" "rustup toolchain install nightly,rustup default nightly,"
  EXTRA_ENV=()
}

test_tool_uv () {
  new_home; make_tool_installers
  EXTRA_ENV=( "${TOOL_ENV[@]}" )
  run -W uv > /dev/null 2>&1
  check "uv: the installer is told not to edit your shell files" "$( grep '^installer uv' "${LOG}" )" "installer uv no_modify_path=1"
  check "uv: that setting does not leak into the shell afterwards" "$( env -i HOME="${H}" zsh -c 'echo ${UV_NO_MODIFY_PATH:-unset}' )" "unset"
  : > "${LOG}"
  EXTRA_ENV=( "${TOOL_ENV[@]}" UV_PYTHON=3.13 )
  run -W uv > /dev/null 2>&1
  check "UV_PYTHON installs that Python" "$( grep -c '^uv python install 3.13$' "${LOG}" )" "1"
  EXTRA_ENV=()
}

test_tool_mise () {
  new_home; make_tool_installers
  EXTRA_ENV=( "${TOOL_ENV[@]}" )
  run -W mise > /dev/null 2>&1
  check "mise: installed where we say, not wherever it likes" "$( grep '^installer mise' "${LOG}" )" "installer mise path=${H}/.local/bin/mise"
  check "mise: activated in the shell" "$( grep -c '^mise activate zsh' "${LOG}" )" "1"
  : > "${LOG}"
  run -W mise > /dev/null 2>&1
  check "mise: activation is cached, so the second run does not run mise" "$( grep -c '^mise activate' "${LOG}" )" "0"
  EXTRA_ENV=( "${TOOL_ENV[@]}" MISE_TOOLS="node@lts python@3.13" )
  run -W mise > /dev/null 2>&1
  check "MISE_TOOLS are installed as global tools" "$( grep -c '^mise use --global node@lts python@3.13$' "${LOG}" )" "1"
  EXTRA_ENV=()
}

test_tools_from_config () {
  new_home; make_tool_installers
  print -r -- 'INSTALL_FNM=true' > "${H}/.ussuri/config"
  EXTRA_ENV=( "${TOOL_ENV[@]}" )
  run > /dev/null 2>&1
  check "INSTALL_FNM=true in the config installs fnm on a login run" "$( grep -c '^installer fnm' "${LOG}" )" "1"
  check "and sets it up" "$( grep -c '^fnm env' "${LOG}" )" "1"
  : > "${LOG}"
  run > /dev/null 2>&1
  check "later logins just set it up" "$( grep -c '^installer' "${LOG}" )/$( grep -c '^fnm env' "${LOG}" )" "0/1"
  new_home; make_tool_installers
  local good
  print -r -- 'INSTALL_FNM=true' > "${H}/.ussuri/config"
  EXTRA_ENV=( "${TOOL_ENV[@]}" FNM_INSTALL_SHA256=0000000000000000000000000000000000000000000000000000000000000000 )
  run > /dev/null 2>&1
  check "a wrong FNM_INSTALL_SHA256 refuses the installer" "$( [[ -x "${H}/.local/share/fnm/fnm" ]] && echo installed || echo refused )" "refused"
  EXTRA_ENV=()
}

test_doctor_tools () {
  healthy_home
  print -r -- 'INSTALL_FNM=true' > "${H}/.ussuri/config"
  local out
  out=$( run --doctor 2>&1 )
  check "doctor notes a tool that is wanted but not installed" "$( print -r -- "${out}" | grep -c 'warn.*fnm' )" "1"
  mkdir -p "${H}/.local/share/fnm"; print -r -- '#!/bin/sh' > "${H}/.local/share/fnm/fnm"; chmod +x "${H}/.local/share/fnm/fnm"
  out=$( run --doctor 2>&1 )
  check "and is happy once it is" "$( print -r -- "${out}" | grep -c 'ok.*fnm' )" "1"
  rm "${H}/.ussuri/config"
  out=$( run --doctor 2>&1 )
  check "and says nothing about tools you have not asked for" "$( print -r -- "${out}" | grep -c -E 'fnm|rustup|mise|uv ' )" "0"
}

test_transmission_blocklist () {
  check "the default blocklist is HTTPS" "$( grep -c -E 'set_env +"TRANSMISSION_BLOCKLIST_URL" +"https://' "${SRC}" )" "1"
  check "and the dead bitsurge.net list is no longer used as a URL" "$( grep -c 'bitsurge.net/public' "${SRC}" )" "0"
  new_home; use_stateful_defaults
  gzip -c < /dev/null > "${TMP}/blocklist.gz"
  local db="${DEFAULTS_DB}" out
  EXTRA_ENV=( TRANSMISSION_BLOCKLIST_URL="file://${TMP}/blocklist.gz" )
  run --defaults > /dev/null 2>&1
  check "a reachable blocklist URL is written" "$( grep -c "^org.m0k.transmission|BlocklistURL|file://${TMP}/blocklist.gz$" "${db}" )" "1"
  # A dead URL must not replace what is there, and must be reported
  new_home; use_stateful_defaults
  print -r -- "org.m0k.transmission|BlocklistURL|https://still.working/list.gz" >> "${db}"
  EXTRA_ENV=( TRANSMISSION_BLOCKLIST_URL="file://${TMP}/does-not-exist.gz" )
  out=$( run --defaults 2>&1 )
  check "an unreachable one is not written over the existing setting" "$( grep -c 'BlocklistURL|https://still.working/list.gz$' "${db}" )" "1"
  check "and it is reported without needing --verbose" "$( print -r -- "${out}" | grep -c 'not reachable' )" "1"
  check "the other Transmission settings are still applied" "$( grep -c '^org.m0k.transmission|BlocklistNew|1$' "${db}" )" "1"
  # Already set: no need to go to the network at all
  new_home; use_stateful_defaults
  print -r -- "org.m0k.transmission|BlocklistURL|file://${TMP}/does-not-exist.gz" >> "${db}"
  out=$( run --defaults 2>&1 )
  check "a setting that already matches is not checked" "$( print -r -- "${out}" | grep -c 'not reachable' )" "0"
  EXTRA_ENV=()
  # It can be set in the config
  new_home; use_stateful_defaults
  print -r -- "TRANSMISSION_BLOCKLIST_URL=file://${TMP}/blocklist.gz" > "${H}/.ussuri/config"
  run --defaults > /dev/null 2>&1
  check "TRANSMISSION_BLOCKLIST_URL can come from the config" "$( grep -c "BlocklistURL|file://${TMP}/blocklist.gz$" "${db}" )" "1"
  # Drift shows the old dead URL as drift to the new one
  new_home; use_stateful_defaults
  print -r -- "org.m0k.transmission|BlocklistURL|http://john.bitsurge.net/public/biglist.p2p.gz" >> "${db}"
  out=$( run --drift settings 2>&1 )
  check "--drift shows the old URL moving to the new one" "$( print -r -- "${out}" | grep -c -E 'BlocklistURL +http://john.bitsurge.net.* -> https://list.iblocklist.com' )" "1"
  use_plain_defaults
}

test_conditional_snippets () {
  new_home
  # A zinit that records what it is asked to load
  print -r -- "zinit () { print -r -- \"zinit \$*\" >> ${LOG}; }" > "${H}/.zinit/zinit.zsh"
  local turbo row osid like want
  for turbo in true false; do
    # OS release (ID|ID_LIKE|expected) on Linux, and macOS with no override
    for row in 'arch||yes' 'endeavouros|arch|yes' 'manjaro|arch|yes' 'ubuntu||no' 'fedora||no' 'debian||no'; do
      osid="${row%%|*}"; want="${row##*|}"; like="${${row#*|}%%|*}"
      print -r -- "ID=${osid}" > "${TMP}/os-release"
      [[ -n "${like}" ]] && print -r -- "ID_LIKE=\"${like}\"" >> "${TMP}/os-release"
      : > "${LOG}"
      EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ZINIT_TURBO="${turbo}" )
      run --zinit > /dev/null 2>&1
      check "turbo=${turbo}: archlinux snippet on ${osid}${like:+ (like ${like})}" "$( grep -c 'snippet OMZP::archlinux' "${LOG}" | awk '{print ($1 > 0) ? "yes" : "no"}' )" "${want}"
    done
    : > "${LOG}"
    EXTRA_ENV=( ZINIT_TURBO="${turbo}" )
    run --zinit > /dev/null 2>&1
    check "turbo=${turbo}: not loaded on macOS" "$( grep -c 'OMZP::archlinux' "${LOG}" )" "0"
    check "turbo=${turbo}: the other snippets still load on macOS" "$( grep -c -E 'snippet OMZP::(git|sudo|aws|kubectl|kubectx|command-not-found)$' "${LOG}" )" "6"
  done
  EXTRA_ENV=()
  check "an unconditional archlinux line is gone from both lists" "$( grep -c -E '^zinit( ice[^;]*;)? *zinit snippet OMZP::archlinux|^zinit snippet OMZP::archlinux' "${ROOT}"/files/zinit/zinit.zsh "${ROOT}"/files/zinit/zinit-turbo.zsh | grep -v ':0' | wc -l | tr -d ' ' )" "0"
}

test_os_is_like () {
  load_function os_is_like
  OS_ID="arch"; OS_LIKE=""; os_is_like arch && ok "arch is arch" || bad "arch is arch"
  OS_ID="manjaro"; OS_LIKE="arch"; os_is_like arch && ok "manjaro is like arch" || bad "manjaro is like arch"
  OS_ID="linuxmint"; OS_LIKE="ubuntu debian"; os_is_like debian && ok "mint is like debian" || bad "mint is like debian"
  OS_ID="ubuntu"; OS_LIKE="debian"; os_is_like arch && bad "ubuntu is not arch" || ok "ubuntu is not arch"
  OS_ID=""; OS_LIKE=""; os_is_like arch && bad "no OS_ID is not arch" || ok "no OS_ID (macOS) is not arch"
  OS_ID="archery"; OS_LIKE="archive"; os_is_like arch && bad "a name containing arch is not arch" || ok "a name containing arch is not arch"
  unset OS_ID OS_LIKE
}

test_history () {
  new_home
  local state
  state=$( history_state )
  check "the history size is raised from the system default" "$( print -r -- "${state}" | sed -E 's/.*size=([0-9]+).*/\1/' )" "50000"
  check "and so is the number saved" "$( print -r -- "${state}" | sed -E 's/.*save=([0-9]+).*/\1/' )" "50000"
  check "consecutive duplicates are not recorded" "$( print -r -- "${state}" | grep -c 'dups=on' )" "1"
  check "commands with a leading space are not recorded" "$( print -r -- "${state}" | grep -c 'space=on' )" "1"
  check "searching skips duplicates" "$( print -r -- "${state}" | grep -c 'find=on' )" "1"
  check "extra blanks are removed" "$( print -r -- "${state}" | grep -c 'blanks=on' )" "1"
  check "history is still shared between shells" "$( print -r -- "${state}" | grep -c 'share=on' )" "1"
  # Usually ~/.zsh_history; a system zshrc that already names one (Alpine's does) is respected, so only that there is one is checked
  check "a history file is chosen, as without one nothing is saved" "$( print -r -- "${state}" | grep -c -E "file=${H}/[^ ]*hist" )" "1"
  EXTRA_ENV=( HISTFILE=/somewhere/else/hist )
  check "an existing HISTFILE is respected" "$( history_state | grep -c 'file=/somewhere/else/hist' )" "1"
  EXTRA_ENV=()
  print -r -- "HISTORY_SIZE=1234" > "${H}/.ussuri/config"
  state=$( history_state )
  check "HISTORY_SIZE in the config sets both" "$( print -r -- "${state}" | grep -c 'size=1234 save=1234' )" "1"
  print -r -- "DO_HISTORY=false" > "${H}/.ussuri/config"
  state=$( history_state )
  check "DO_HISTORY=false leaves the system settings alone" "$( print -r -- "${state}" | grep -c -E 'size=50000|dups=on|space=on' )" "0"
  print -r -- "SHARE_HISTORY=false" > "${H}/.ussuri/config"
  state=$( history_state )
  check "SHARE_HISTORY=false still turns sharing off" "$( print -r -- "${state}" | grep -c 'share=on' )" "0"
  check "and the other history settings still apply" "$( print -r -- "${state}" | grep -c 'dups=on' )" "1"
  rm -f "${H}/.ussuri/config"
  check "the history settings are not applied by --help or --version" "$( run --version 2>&1 | wc -l | tr -d ' ' )" "1"
}

test_history_substring_search () {
  local list name
  for name in zinit.zsh zinit-turbo.zsh; do
    list="${ROOT}/files/zinit/${name}"
    check "${name}: loads zsh-history-substring-search" "$( grep -c 'zinit light zsh-users/zsh-history-substring-search' "${list}" )" "1"
    check "${name}: after zsh-syntax-highlighting, as its README requires" "$( grep -o 'zinit \(light\|snippet\) [^ ;]*' "${list}" | grep -n -E 'zsh-syntax-highlighting|zsh-history-substring-search' | cut -d: -f2 | awk '{print $3}' | tr '\n' ' ' )" "zsh-users/zsh-syntax-highlighting zsh-users/zsh-history-substring-search "
    check "${name}: binds the keys" "$( grep -c 'bind_history_search' "${list}" )" "1"
  done
  check "turbo: binds the keys once the plugin has loaded, not before (the widgets don't exist until then)" "$( grep -c -E 'ice wait lucid atload"bind_history_search"; zinit light zsh-users/zsh-history-substring-search' "${ROOT}/files/zinit/zinit-turbo.zsh" )" "1"
  check "eager: binds on the line after the plugin" "$( grep -A1 'zinit light zsh-users/zsh-history-substring-search' "${ROOT}/files/zinit/zinit.zsh" | tail -1 )" "bind_history_search"
}

test_bind_history_search () {
  zle -N history-substring-search-up true 2> /dev/null
  zle -N history-substring-search-down true 2> /dev/null
  load_function bind_history_search
  bind_history_search
  local bound
  bound=$( bindkey | grep history-substring-search )
  check "Up is bound in both keypad modes" "$( print -r -- "${bound}" | grep -c -E '"\^\[(\[|O)A" history-substring-search-up' )" "2"
  check "and Down" "$( print -r -- "${bound}" | grep -c -E '"\^\[(\[|O)B" history-substring-search-down' )" "2"
  check "duplicates in history are skipped, to match hist_find_no_dups" "${HISTORY_SUBSTRING_SEARCH_ENSURE_UNIQUE}" "1"
  check "it succeeds even if a widget is missing (plugin did not load)" "$( zsh -c 'eval "$(sed -n "/^bind_history_search () {/,/^}/p" "$1")"; bind_history_search 2> /dev/null; echo $?' zsh "${SRC}" )" "0"
  unset HISTORY_SUBSTRING_SEARCH_ENSURE_UNIQUE
}

test_forgit () {
  local list name rename names=( ga gbd gbl gcb gcf gclean gco gcp gd glo grb grh grs gss gsw gwt )
  for name in zinit.zsh zinit-turbo.zsh; do
    list="${ROOT}/files/zinit/${name}"
    check "${name}: loads wfxr/forgit" "$( grep -c 'zinit light wfxr/forgit' "${list}" )" "1"
    check "${name}: renames its clashing aliases first (forgit reads the variables as it loads)" "$( grep -n -E '^export forgit_|zinit light wfxr/forgit' "${list}" | cut -d: -f1 | paste -sd' ' - | awk '{print ($1 < $2) ? "before" : "after"}' )" "before"
    rename=$( grep -E '^export forgit_' "${list}" )
    check "${name}: renames all 16 aliases that clash with the git snippet" "$( print -r -- "${rename}" | grep -o 'forgit_[a-z_]*=' | wc -l | tr -d ' ' )" "16"
    check "${name}: every new name starts with fg, which no git snippet alias does" "$( print -r -- "${rename}" | grep -o 'forgit_[a-z_]*=[a-z]*' | grep -v -c -E '=fg[a-z]+$' )" "0"
    check "${name}: git snippet is loaded as before" "$( grep -c 'snippet OMZP::git' "${list}" )" "1"
  done
  # The aliases that clash, from the git snippet, and what they are renamed to
  local a
  for a in ${names}; do
    check "turbo: forgit's ${a} is renamed to f${a}" "$( grep -c -E "^export .*=f${a}( |\$)" "${ROOT}/files/zinit/zinit-turbo.zsh" )" "1"
  done
  check "both lists rename them the same way" "$( grep -E '^export forgit_' "${ROOT}/files/zinit/zinit.zsh" )" "$( grep -E '^export forgit_' "${ROOT}/files/zinit/zinit-turbo.zsh" )"
  check "turbo: the last line is still the one that runs compinit after everything else" "$( tail -1 "${ROOT}/files/zinit/zinit-turbo.zsh" | grep -c 'compinit' )" "1"
}

test_compinit_insecure () {
  # The deferred compinit must not stop on compinit's question about insecure directories. An insecure one is left
  # out of fpath (its completions are not loaded), the others load, and the one left out is named on stderr
  local bad="${TMP}/compbad" good="${TMP}/compgood" out
  mkdir -p "${bad}" "${good}"; chmod 777 "${bad}"; chmod 755 "${good}"
  print -r -- '#compdef foo' > "${bad}/_foo"; print -r -- '#compdef bar' > "${good}/_bar"
  out=$( zmodload zsh/datetime; autoload -Uz compinit; load_function ussuri_compinit
    fpath=( "${bad}" "${good}" $fpath )
    ussuri_compinit < /dev/null
    print -r -- "left in fpath: $(( ${fpath[(Ie)${bad}]} )) $(( ${fpath[(Ie)${good}]} ))"
    print -r -- "bar: ${+functions[_bar]} foo: ${+functions[_foo]}" ) 2> /dev/null
  check "the insecure directory is left out of fpath, the secure one is kept" "$( print -r -- "${out}" | grep 'left in fpath' )" "left in fpath: 0 1"
  check "and its completions are not loaded" "$( print -r -- "${out}" | grep -c 'foo: 0' )" "1"
  check "and the secure one's are" "$( print -r -- "${out}" | grep -c 'bar: 1' )" "1"
  check "and it is named on stderr" "$( zmodload zsh/datetime; autoload -Uz compinit; load_function ussuri_compinit; fpath=( "${bad}" $fpath ); ussuri_compinit < /dev/null 2>&1 | grep -c "compinit left out insecure completion directories: ${bad}" )" "1"
  # The system's own directories can be reported on a runner, so only the secure one is checked for: it is never named
  check "a secure directory is never named" "$( zmodload zsh/datetime; autoload -Uz compinit; load_function ussuri_compinit; fpath=( "${good}" $fpath ); ussuri_compinit < /dev/null 2>&1 | grep -c "${good}" )" "0"
  chmod 755 "${bad}"
}

test_plain_completion () {
  # PLAIN_COMPLETION gives the commands it names file name completion only, once compinit has run (each check has its own HOME, so a cached .zcompdump from another one is not read); unset it is ffmpeg and ffprobe
  local d="${TMP}/comppl"; mkdir -p "${d}"
  print -r -- '#compdef foo' > "${d}/_foo"
  check "named commands get _files" "$( HOME="${TMP}/pc1"; mkdir -p "${HOME}"; zmodload zsh/datetime; autoload -Uz compinit; load_function ussuri_compinit
    fpath=( "${d}" $fpath ); PLAIN_COMPLETION="foo bar"; ussuri_compinit < /dev/null 2> /dev/null
    print -r -- "${_comps[foo]} ${_comps[bar]}" )" "_files _files"
  check "empty leaves the command's own completion" "$( HOME="${TMP}/pc2"; mkdir -p "${HOME}"; zmodload zsh/datetime; autoload -Uz compinit; load_function ussuri_compinit
    fpath=( "${d}" $fpath ); PLAIN_COMPLETION=""; ussuri_compinit < /dev/null 2> /dev/null
    print -r -- "${_comps[foo]}" )" "_foo"
  check "unset means ffmpeg and ffprobe" "$( HOME="${TMP}/pc3"; mkdir -p "${HOME}"; zmodload zsh/datetime; autoload -Uz compinit; load_function ussuri_compinit
    unset PLAIN_COMPLETION; ussuri_compinit < /dev/null 2> /dev/null
    print -r -- "${_comps[ffmpeg]} ${_comps[ffprobe]}" )" "_files _files"
}

test_plugin_exclude () {
  # PLUGIN_EXCLUDE leaves out the plugins it names, matched exactly, in the shipped lists and every login
  healthy_home
  local log="${TMP}/zinit.log"
  check "off by default" "$( run --get PLUGIN_EXCLUDE 2>&1 )" "PLUGIN_EXCLUDE is not set"
  print -r -- 'zinit () { print -r -- "zinit $*" >> '"${log}"' }' > "${H}/.zinit/zinit.zsh"
  rm -f "${log}"; run > /dev/null 2>&1
  check "by default a snippet in the list is loaded" "$( grep -c 'snippet OMZP::sudo' "${log}" )" "1"
  rm -f "${log}"; EXTRA_ENV=( PLUGIN_EXCLUDE="OMZP::sudo wfxr/forgit" ); run > /dev/null 2>&1; EXTRA_ENV=()
  check "an excluded snippet is not loaded" "$( grep -c 'snippet OMZP::sudo' "${log}" )" "0"
  check "an excluded plugin is not" "$( grep -c 'light wfxr/forgit' "${log}" )" "0"
  check "the others are" "$( grep -c 'snippet OMZP::git' "${log}" )" "1"
  rm -f "${log}"; EXTRA_ENV=( PLUGIN_EXCLUDE="OMZP::sud wfxr" ); run > /dev/null 2>&1; EXTRA_ENV=()
  check "a name is matched exactly, so a part of one excludes nothing" "$( grep -c 'snippet OMZP::sudo' "${log}" )" "1"
  rm -f "${log}"; run --set PLUGIN_EXCLUDE "OMZP::git" > /dev/null 2>&1; run > /dev/null 2>&1
  check "a setting saved with --set applies at the next login" "$( grep -c 'snippet OMZP::git' "${log}" )" "0"
  check "and --get shows it" "$( run --get PLUGIN_EXCLUDE 2>&1 )" "PLUGIN_EXCLUDE=OMZP::git  (config: ${H}/.ussuri/config)"
  local excl
  excl=$( load_function plugin_excluded; PLUGIN_EXCLUDE="OMZP::sudo wfxr/forgit"
    plugin_excluded "zinit ice wait lucid; zinit snippet OMZP::sudo" && print -r -- yes || print -r -- no
    plugin_excluded "zinit ice wait lucid; zinit light wfxr/forgit" && print -r -- yes || print -r -- no
    plugin_excluded "zinit ice wait lucid; zinit snippet OMZP::sudoers" && print -r -- yes || print -r -- no
    plugin_excluded "bind_history_search" && print -r -- yes || print -r -- no )
  check "the names are matched in the lines that load them, and nothing else is" "$( print -r -- "${excl}" | tr '\n' ' ' )" "yes yes no no "
}

test_vi_mode () {
  # VI_MODE is off by default: no vi plugin is loaded, and the Emacs bindings stay. On, the plugin is loaded by both
  # lists, before the other key binding plugins
  healthy_home
  local cfg="${H}/.ussuri/config" log="${TMP}/zinit.log"
  check "off by default" "$( run --get VI_MODE 2>&1 )" "VI_MODE=false  (default)"
  check "the template lists it" "$( grep -c '^#VI_MODE=true' "${ROOT}/ussuri.zsh" )" "1"
  run --set VI_MODE true > /dev/null 2>&1
  check "it can be set" "$( grep -c '^VI_MODE=true$' "${cfg}" )" "1"
  run --set VI_MODE maybe > /dev/null 2>&1; check "and only true or false" "$( grep -c '^VI_MODE=maybe' "${cfg}" )" "0"
  rm -f "${cfg}"
  print -r -- 'zinit () { print -r -- "zinit $*" >> '"${log}"' }' > "${H}/.zinit/zinit.zsh"
  rm -f "${log}"; run > /dev/null 2>&1
  check "a login with it off loads no vi plugin" "$( grep -c 'zsh-vi-mode' "${log}" 2> /dev/null || true )" "0"
  rm -f "${log}"; EXTRA_ENV=( VI_MODE=true ); run > /dev/null 2>&1; EXTRA_ENV=()
  check "a login with VI_MODE=true loads it" "$( grep -c 'light jeffreytse/zsh-vi-mode' "${log}" )" "1"
  check "turbo (the default) defers it, like the other plugins" "$( grep -B1 'light jeffreytse/zsh-vi-mode' "${log}" | head -1 )" "zinit ice wait lucid"
  check "it is loaded before syntax highlighting" "$( awk '/light jeffreytse\/zsh-vi-mode/ {v=NR} /light zsh-users\/zsh-syntax-highlighting/ {h=NR} END {print (v && h && v < h) ? "yes" : "no"}' "${log}" )" "yes"
  check "both lists guard it" "$( grep -c 'if \[\[ "${VI_MODE}" == true \]\]; then zinit' "${ROOT}/files/zinit/zinit.zsh" "${ROOT}/files/zinit/zinit-turbo.zsh" | awk -F: '{s+=$2} END {print s}' )" "2"
}

test_changelog () {
  # --changelog prints the changelog next to the script, or the copy in the work directory (an installed script has none
  # next to it). Its newest entry is this version, and the entries are in order, newest first (the order is checked by
  # the version numbers, as the update check compares them)
  healthy_home
  local out version heads
  version=$( run --version 2>&1 )
  cp "${ROOT}/CHANGELOG.md" "${TMP}/CHANGELOG.md"
  out=$( run --changelog 2>&1 )
  check "prints the changelog next to the script" "$( print -r -- "${out}" | grep -c '^# Changelog' )" "1"
  check "its newest entry is this version" "$( print -r -- "${out}" | grep -m1 '^## \[' | cut -d' ' -f2 )" "[${version}]"
  heads=$( print -r -- "${out}" | grep -o -E '^## \[[0-9.]+\]' | tr -d '#[] ' )
  check "the entries are newest first" "$( print -r -- "${heads}" | diff -q - <( print -r -- "${heads}" | sort -t. -k1,1nr -k2,2nr -k3,3nr ) > /dev/null && echo yes || echo no )" "yes"
  rm -f "${TMP}/CHANGELOG.md"
  mkdir -p "${H}/.ussuri"; cp "${ROOT}/CHANGELOG.md" "${H}/.ussuri/CHANGELOG.md"
  out=$( run --changelog 2>&1 )
  check "with none next to it, the copy in the work directory is printed" "$( print -r -- "${out}" | grep -m1 '^## \[' | cut -d' ' -f2 )" "[${version}]"
}

test_timing_runs () {
  # --runs N runs N real timed logins and reports each step's median, least, most and how many logins gave it a value.
  # The median is between the least and the most, for an odd and an even number of logins
  healthy_home
  run > /dev/null 2>&1
  run > /dev/null 2>&1
  local out rc rows
  out=$( run --runs 3 2>&1 ); rc=$?
  check "reports the median of three logins" "$( print -r -- "${out}" | grep -c '^Startup timing, the median of 3 logins' )" "1"
  check "and exits 0" "${rc}" "0"
  rows=$( print -r -- "${out}" | grep -c -E '^  [a-z]' )
  check "a row for each step, each from all three logins" "$( print -r -- "${out}" | grep -c -E '^  [a-z].* +3$' )" "$(( rows - 1 ))"
  check "the total's median is between its least and its most" "$( print -r -- "${out}" | awk '/^  total/ {print ($2 >= $3 && $2 <= $4) ? "yes" : "no"}' )" "yes"
  check "the first step's median is between its least and its most" "$( print -r -- "${out}" | awk '/^  config files/ {print ($(NF-3) >= $(NF-2) && $(NF-3) <= $(NF-1)) ? "yes" : "no"}' )" "yes"
  out=$( run --runs 2 2>&1 )
  check "two logins: the median is the mean of the two" "$( print -r -- "${out}" | awk '/^  total/ {print ($2 >= $3 && $2 <= $4) ? "yes" : "no"}' )" "yes"
  check "and each row says two" "$( print -r -- "${out}" | grep -c -E '^  total .* 2$' )" "1"
  out=$( run --runs 0 2>&1 ); rc=$?
  check "0 logins is refused" "$( print -r -- "${out}" | grep -c 'needs a number from 1 to 50' )" "1"
  check "(and exits 1)" "${rc}" "1"
  out=$( run --runs 51 2>&1 ); rc=$?
  check "more than 50 is refused" "$( print -r -- "${out}" | grep -c 'needs a number from 1 to 50' )" "1"
  out=$( run --runs many 2>&1 ); rc=$?
  check "and a word" "$( print -r -- "${out}" | grep -c 'needs a number from 1 to 50' )" "1"
}

test_selftest () {
  # --selftest loads the eager plugin list in a throwaway home: plugins that are not in the copy are skipped (never
  # cloned), a plugin that fails is reported with its error and fails the check, and the real home is not touched
  healthy_home
  local out rc before after
  before=$( find "${H}" | sort | cksum )
  out=$( run --selftest 2>&1 ); rc=$?
  # On a runner that fails this check, the lines that failed are shown here (the check itself only counts them)
  print -r -- "${out}" | grep -E '^fail' | sed 's/^/selftest: /'
  check "a plugin that is not installed is skipped, not cloned" "$( print -r -- "${out}" | grep -c '^skip  ' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  check "and nothing fails" "$( print -r -- "${out}" | grep -c '^fail' )" "0"
  check "and the check passes" "${rc}" "0"
  check "it says the throwaway home was removed" "$( print -r -- "${out}" | grep -c 'nothing in your home was changed' )" "1"
  check "no clone is attempted" "$( grep -c 'git clone' "${LOG}" )" "0"
  after=$( find "${H}" | sort | cksum )
  check "the real home is unchanged" "${after}" "${before}"
  mkdir -p "${H}/.zinit/plugins/zsh-users---zsh-syntax-highlighting"
  print -r -- 'zinit () { [[ "$*" == *syntax-highlighting* ]] && { print -u2 -r -- "boom"; return 3 }; return 0 }' > "${H}/.zinit/zinit.zsh"
  out=$( run --selftest 2>&1 ); rc=$?
  check "a plugin that fails is reported with its error" "$( print -r -- "${out}" | grep -c '^fail  zsh-users/zsh-syntax-highlighting  exit 3: boom$' )" "1"
  check "and the check fails" "${rc}" "1"
  print -r -- 'zinit () { [[ "$*" == *syntax-highlighting* ]] && print -u2 -r -- "careful"; return 0 }' > "${H}/.zinit/zinit.zsh"
  out=$( run --selftest 2>&1 ); rc=$?
  check "a plugin that loads with a message is a warning, and passes" "$( print -r -- "${out}" | grep -c '^warn  zsh-users/zsh-syntax-highlighting  loaded, with a message: careful$' )" "1"
  check "(and the check passes)" "${rc}" "0"
  rm -rf "${H}/.ussuri/files"
  out=$( run --selftest 2>&1 ); rc=$?
  check "without the plugin lists it says so, and fails" "$( print -r -- "${out}" | grep -c 'no plugin lists' )" "1"
  check "(and the check fails)" "${rc}" "1"
}

test_you_should_use () {
  local list name
  for name in zinit.zsh zinit-turbo.zsh; do
    list="${ROOT}/files/zinit/${name}"
    check "${name}: loads zsh-you-should-use" "$( grep -c 'zinit light MichaelAquilina/zsh-you-should-use' "${list}" )" "1"
  done
  check "turbo: loaded after the prompt like the other plugins" "$( grep -c -E 'ice wait lucid; zinit light MichaelAquilina/zsh-you-should-use' "${ROOT}/files/zinit/zinit-turbo.zsh" )" "1"
  check "turbo: compinit is still the last line" "$( tail -1 "${ROOT}/files/zinit/zinit-turbo.zsh" | grep -c 'compinit' )" "1"
}

test_everyday_snippets () {
  new_home
  print -r -- "zinit () { print -r -- \"zinit \$*\" >> ${LOG}; }" > "${H}/.zinit/zinit.zsh"
  local turbo snip
  for turbo in true false; do
    : > "${LOG}"
    EXTRA_ENV=( ZINIT_TURBO="${turbo}" )
    run --zinit > /dev/null 2>&1
    for snip in OMZL::clipboard.zsh OMZP::extract OMZP::copypath OMZP::copyfile OMZP::copybuffer OMZP::fancy-ctrl-z; do
      check "turbo=${turbo}: ${snip} is loaded" "$( grep -c "snippet ${snip}\$" "${LOG}" )" "1"
    done
    check "turbo=${turbo}: the clipboard library comes before the plugins that call clipcopy" "$( grep -n -E 'snippet (OMZL::clipboard.zsh|OMZP::copypath)$' "${LOG}" | sed 's/.*snippet //' | tr '\n' ' ' )" "OMZL::clipboard.zsh OMZP::copypath "
  done
  EXTRA_ENV=()
}

test_tool_snippets () {
  new_home
  print -r -- "zinit () { print -r -- \"zinit \$*\" >> ${LOG}; }" > "${H}/.zinit/zinit.zsh"
  local turbo row osid like want snip tool
  local have_docker="no"
  # The script puts /usr/local/bin and friends on the PATH itself, so a docker installed there counts
  [[ -n "$( env -i PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/opt/local/sbin:/usr/bin:/bin:/usr/sbin:/sbin sh -c 'command -v docker' )" ]] && have_docker="host"
  # A guarded line is tested with the tool stubbed in and then without it
  stub docker "exit 0"
  stub docker-compose "exit 0"
  stub systemctl "exit 0"
  for turbo in true false; do
    : > "${LOG}"
    EXTRA_ENV=( ZINIT_TURBO="${turbo}" )
    run --zinit > /dev/null 2>&1
    for snip in brew docker docker-compose; do
      check "turbo=${turbo}: ${snip} snippet when the command exists (macOS)" "$( grep -c "snippet OMZP::${snip}\$" "${LOG}" )" "1"
    done
    check "turbo=${turbo}: no systemd snippet on macOS, though systemctl is there" "$( grep -c 'OMZP::systemd' "${LOG}" )" "0"
    check "turbo=${turbo}: no debian or dnf snippet on macOS" "$( grep -c -E 'OMZP::(debian|dnf)' "${LOG}" )" "0"
    check "turbo=${turbo}: no macos snippet (it needs files a snippet does not fetch)" "$( grep -c 'OMZP::macos' "${LOG}" )" "0"
    # OS release (ID|ID_LIKE|snippet that loads|snippet that does not)
    for row in 'ubuntu|debian|debian|dnf' 'linuxmint|ubuntu debian|debian|dnf' 'fedora||dnf|debian' 'rocky|rhel fedora|dnf|debian' 'arch||none|debian'; do
      osid="${row%%|*}"; like="${${row#*|}%%|*}"; want="${${row#*|*|}%%|*}"; snip="${row##*|}"
      print -r -- "ID=${osid}" > "${TMP}/os-release"
      [[ -n "${like}" ]] && print -r -- "ID_LIKE=\"${like}\"" >> "${TMP}/os-release"
      : > "${LOG}"
      EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ZINIT_TURBO="${turbo}" )
      run --zinit > /dev/null 2>&1
      [[ "${want}" != none ]] && check "turbo=${turbo}: ${want} snippet on ${osid}${like:+ (like ${like})}" "$( grep -c "snippet OMZP::${want}\$" "${LOG}" )" "1"
      check "turbo=${turbo}: no ${snip} snippet on ${osid}" "$( grep -c "OMZP::${snip}\$" "${LOG}" )" "0"
      check "turbo=${turbo}: systemd snippet on ${osid} (systemctl is there)" "$( grep -c 'snippet OMZP::systemd$' "${LOG}" )" "1"
    done
  done
  rm -f "${STUBS}/docker" "${STUBS}/docker-compose" "${STUBS}/systemctl"
  : > "${LOG}"
  EXTRA_ENV=( ZINIT_TURBO=true )
  run --zinit > /dev/null 2>&1
  [[ "${have_docker}" == no ]] && check "no docker snippet when docker is not there" "$( grep -c 'OMZP::docker$' "${LOG}" )" "0"
  check "brew is still loaded (its stub is there)" "$( grep -c 'snippet OMZP::brew$' "${LOG}" )" "1"
  EXTRA_ENV=()
  for tool in zinit.zsh zinit-turbo.zsh; do
    check "${tool}: every guarded snippet is on one line with its guard" "$( grep -c -E '^if .*; then .*snippet OMZP::(brew|docker|docker-compose|systemd|debian|dnf); fi$' "${ROOT}/files/zinit/${tool}" )" "6"
  done
}

test_common_aliases () {
  local list name out
  for name in zinit.zsh zinit-turbo.zsh; do
    list="${ROOT}/files/zinit/${name}"
    check "${name}: loads common-aliases" "$( grep -c 'zinit snippet OMZP::common-aliases$' "${list}" )" "1"
  done
  check "turbo: the marks run as the snippet's atinit and atload, in its own deferred step" "$( grep -c -E 'ice wait lucid atinit"mark_aliases" atload"plain_file_aliases; lsd_for_ls; ignore_new_aliases"; zinit snippet OMZP::common-aliases$' "${ROOT}/files/zinit/zinit-turbo.zsh" )" "1"
  check "eager: marks the aliases before the snippet and ignores the new ones after it" "$( grep -B1 -A1 'zinit snippet OMZP::common-aliases$' "${ROOT}/files/zinit/zinit.zsh" | grep -v '^--' | tr '\n' ' ' )" "mark_aliases zinit snippet OMZP::common-aliases plain_file_aliases "
  load_function mark_aliases
  load_function ignore_new_aliases
  out=$( typeset -ga ALIASES_MARK GALIASES_MARK
    alias before="echo before"; alias -g BG="| cat"
    YSU_IGNORED_ALIASES=( mine ); YSU_IGNORED_GLOBAL_ALIASES=( MYG )
    mark_aliases
    alias ll="ls -l"; alias l="ls"; alias -g HH="| head"
    ignore_new_aliases
    local -a plain=( ${(o)YSU_IGNORED_ALIASES} ) global=( ${(o)YSU_IGNORED_GLOBAL_ALIASES} )
    print -r -- "${plain}|${global}" )
  check "only the aliases added after the mark are ignored, yours are kept, and global ones are handled too" "${out}" "l ll mine|HH MYG"
  out=$( typeset -ga ALIASES_MARK GALIASES_MARK
    mark_aliases
    ignore_new_aliases
    print -r -- "${#YSU_IGNORED_ALIASES}|${#YSU_IGNORED_GLOBAL_ALIASES}" )
  check "nothing new, nothing ignored" "${out}" "0|0"
  load_function plain_file_aliases
  out=$( alias rm="rm -i" cp="cp -i" mv="mv -f" ll="ls -l"
    plain_file_aliases
    print -r -- "${aliases[rm]-none}|${aliases[cp]-none}|${aliases[mv]-none}|${aliases[ll]-none}" )
  check "rm and cp lose the -i alias, an alias of yours (mv -f) and other aliases stay" "${out}" "none|none|mv -f|ls -l"
  out=$( plain_file_aliases; print -r -- "ok" )
  check "with no such aliases it does nothing" "${out}" "ok"
}

test_lsd_for_ls () {
  local d out
  d="$( mktemp -d )"
  printf '#!/bin/sh\nexit 0\n' > "${d}/lsd"
  chmod +x "${d}/lsd"
  load_function lsd_for_ls
  out=$( PATH="${d}:/usr/bin:/bin"; unalias ls 2> /dev/null; lsd_for_ls; print -r -- "${aliases[ls]-none}" )
  check "ls becomes lsd when lsd is on the path" "${out}" "lsd"
  out=$( PATH="/usr/bin:/bin"; unalias ls 2> /dev/null; lsd_for_ls; print -r -- "${aliases[ls]-none}" )
  check "ls is left alone when lsd is not installed" "${out}" "none"
  rm -rf "${d}"
}

test_zoxide () {
  new_home
  local f state
  for f in macos.brew ubuntu.apt arch.pacman endeavouros.pacman fedora.dnf alpine.apk nix.nix; do
    check "zoxide is in files/packages/${f}" "$( grep -c '^zoxide$' "${ROOT}/files/packages/${f}" )" "1"
  done
  run > /dev/null 2>&1
  check "a login runs zoxide init once to build the cache" "$( calls 'zoxide init zsh' )" "1"
  check "the cache holds its output" "$( cat "${H}"/.ussuri/cache/*zoxide* 2> /dev/null | grep -c 'ZOXIDE_INIT_RAN' )" "1"
  : > "${LOG}"
  run > /dev/null 2>&1
  check "later logins do not run zoxide at all" "$( calls 'zoxide' )" "0"
  state=$( env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm PATH="${TEST_PATH_PREFIX}${STUBS}:/usr/bin:/bin:/usr/sbin:/sbin" zsh -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1; print -r -- "ran=${ZOXIDE_INIT_RAN:-no} fn=${+functions[__zoxide_z]}"' zsh "${SCRIPT}" )
  check "and a login shell ends up with what init defines (from the cache)" "${state}" "ran=1 fn=1"
  EXTRA_ENV=( INSTALL_ZOXIDE=false ); : > "${LOG}"
  run > /dev/null 2>&1
  EXTRA_ENV=()
  check "INSTALL_ZOXIDE=false skips it" "$( calls 'zoxide' )" "0"
  EXTRA_ENV=( DO_CACHE_INIT=false ); : > "${LOG}"
  run > /dev/null 2>&1; run > /dev/null 2>&1
  EXTRA_ENV=()
  check "DO_CACHE_INIT=false runs init every time" "$( calls 'zoxide init zsh' )" "2"
  check "a manual run (-N, no environment setup) does not touch it" "$( : > "${LOG}"; run -N > /dev/null 2>&1; calls 'zoxide' )" "0"
}

test_zoxide_missing () {
  new_home
  rm "${STUBS}/zoxide"
  local out
  out=$( run 2>&1 ); local rc=$?
  check "without zoxide a login is silent and succeeds" "${rc}:${#out}" "0:0"
  check "and builds no cache" "$( nfiles "${H}/.ussuri/cache/*zoxide*" )" "0"
  out=$( run --doctor 2>&1 )
  check "doctor says it is missing and how to get it" "$( print -r -- "${out}" | grep -c 'warn.*zoxide.*not installed' )" "1"
  stub zoxide "echo \"zoxide \$*\" >> ${LOG}; [ \"\$1\" = init ] && printf 'export ZOXIDE_INIT_RAN=1\\n__zoxide_z () { :; }\\n'; exit 0"
  out=$( run --doctor 2>&1 )
  check "and is happy once it is there" "$( print -r -- "${out}" | grep -c 'ok.*zoxide' )" "1"
  EXTRA_ENV=( INSTALL_ZOXIDE=false )
  out=$( run --doctor 2>&1 )
  EXTRA_ENV=()
  check "doctor says nothing when you have turned it off" "$( print -r -- "${out}" | grep -c zoxide )" "0"
}

test_zoxide_completion () {
  load_function register_zoxide_completion
  local calls=()
  compdef () { calls+=( "$*" ) }
  # Both zoxide's completion function and compdef exist: registered for z
  __zoxide_z_complete () { :; }
  register_zoxide_completion
  check "registers zoxide's completion for z once compdef exists" "${calls[*]}" "__zoxide_z_complete z"
  # zoxide not set up: nothing, and no error
  unfunction __zoxide_z_complete
  calls=()
  register_zoxide_completion; local rc=$?
  check "does nothing without zoxide, and succeeds" "${#calls}:${rc}" "0:0"
  # compdef not there yet (compinit has not run): nothing, and no error
  unfunction compdef
  __zoxide_z_complete () { :; }
  register_zoxide_completion; rc=$?
  check "does nothing before compinit, and succeeds" "${rc}" "0"
  unfunction __zoxide_z_complete
  check "turbo: the completion is registered right after compinit, in the same step" "$( tail -1 "${ROOT}/files/zinit/zinit-turbo.zsh" | grep -c 'compinit.*zinit cdreplay -q; register_zoxide_completion"' )" "1"
}

test_assume_yes () {
  make_linux_stubs
  local sw
  # apt: -y is always passed, but debconf dialogs can still prompt, so --yes also turns them off
  linux_packages apt ubuntu "" ubuntu.apt
  check "without --yes apt is run as before" "$( grep -c '^'"${SUDO_WORD}"'apt install -y ansible$' "${LOG}" )" "1"
  for sw in -y --yes --assume-yes; do
    new_home
    print -r -- "ID=ubuntu" > "${TMP}/os-release"; print -r -- "git" > "${H}/.ussuri/apt.list"
    EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); : > "${LOG}"
    run -P ${sw} > /dev/null 2>&1
    EXTRA_ENV=()
    check "${sw}: apt gets no debconf dialogs" "$( grep -c '^'"${DEBCONF_WORD}"'apt install -y ansible$' "${LOG}" )" "1"
  done
  new_home
  print -r -- "ID=arch" > "${TMP}/os-release"; print -r -- "git" > "${H}/.ussuri/pacman.list"
  EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); : > "${LOG}"
  run -P -y > /dev/null 2>&1
  EXTRA_ENV=()
  check "pacman is unchanged by --yes (it never prompts)" "$( grep -c '^'"${SUDO_WORD}"'pacman --noconfirm --needed -S ansible$' "${LOG}" )" "1"
  check "-y takes no value, so a switch after it is still a switch" "$( run -y -v --version 2>&1 | tail -1 )" "$( grep -m1 '^# Version:' "${SRC}" | awk '{print $3}' )"
  new_home
  print -r -- "ASSUME_YES=true" > "${H}/.ussuri/config"
  print -r -- "ID=ubuntu" > "${TMP}/os-release"; print -r -- "git" > "${H}/.ussuri/apt.list"
  EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); : > "${LOG}"
  run -P > /dev/null 2>&1
  EXTRA_ENV=()
  check "ASSUME_YES=true in the config does the same without the switch" "$( grep -c '^'"${DEBCONF_WORD}"'apt install -y ansible$' "${LOG}" )" "1"
}

test_assume_yes_confirm () {
  command -v python3 > /dev/null 2>&1 || { print "  skip  assume-yes confirm (no python3)"; return }
  new_home
  run_limited --defaults --confirm < /dev/null > /dev/null 2>&1
  check "--confirm with no terminal and no --yes runs nothing" "$( calls 'defaults write' )" "0"
  : > "${LOG}"
  run_limited --defaults --confirm --yes < /dev/null > /dev/null 2>&1
  check "--yes answers the --confirm prompts, even with no terminal" "$( [[ $( calls 'defaults write' ) -gt 100 ]] && echo yes || echo no )" "yes"
  new_home; : > "${LOG}"
  local out
  out=$( run_on_tty n --defaults --confirm --yes 2>&1 )
  check "and on a terminal it does not ask" "$( print -r -- "${out}" | grep -c '\[y/n\]' )" "0"
  check "while still running everything" "$( [[ $( calls 'defaults write' ) -gt 100 ]] && echo yes || echo no )" "yes"
}

test_assume_yes_homebrew_installer () {
  new_home
  # No brew anywhere, so the script has to run the installer. The stand-in installer records whether
  # it was told to be non-interactive, then provides a brew so the run can carry on
  rm "${STUBS}/brew" "${TMP}/brew/bin/brew"
  local inst="${TMP}/brew-install.sh"
  cat > "${inst}" << EOF
#!/bin/sh
echo "installer noninteractive=\${NONINTERACTIVE:-unset}" >> ${LOG}
mkdir -p ${TMP}/brew/bin
printf '#!/bin/sh\nexit 0\n' > ${TMP}/brew/bin/brew; chmod +x ${TMP}/brew/bin/brew
EOF
  EXTRA_ENV=( BREW_INSTALL_URL="file://${inst}" ); : > "${LOG}"
  run -P > /dev/null 2>&1
  check "without --yes the Homebrew installer is left to ask" "$( grep '^installer' "${LOG}" )" "installer noninteractive=unset"
  rm -f "${TMP}/brew/bin/brew"; : > "${LOG}"
  run -P -y > /dev/null 2>&1
  EXTRA_ENV=()
  check "with --yes it is told not to (NONINTERACTIVE=1)" "$( grep '^installer' "${LOG}" )" "installer noninteractive=1"
  check "and that does not leak into the shell afterwards" "$( env -i HOME="${H}" zsh -c 'echo ${NONINTERACTIVE:-unset}' )" "unset"
  # put the stubs back for the tests that follow
  make_stubs
}

test_prompt_engine () {
  new_home
  check "the default is powerlevel10k alone: its config is used, oh-my-posh is not set up" "$( prompt_state )" "p10k=1 engine=p10k posh=0"
  print -r -- "PROMPT_ENGINE=posh" > "${H}/.ussuri/config"
  check "PROMPT_ENGINE=posh: oh-my-posh only" "$( prompt_state )" "p10k=no engine=posh posh=1"
  print -r -- "PROMPT_ENGINE=none" > "${H}/.ussuri/config"
  check "PROMPT_ENGINE=none: neither" "$( prompt_state )" "p10k=no engine=none posh=0"
  print -r -- "PROMPT_ENGINE=starship" > "${H}/.ussuri/config"
  local out
  out=$( EXTRA_ENV=(); run 2>&1 )
  check "an unknown engine falls back to p10k and says so" "$( prompt_state ) / $( print -r -- "${out}" | grep -c "Unknown prompt engine 'starship'" )" "p10k=1 engine=p10k posh=0 / 1"
  rm -f "${H}/.ussuri/config"
  EXTRA_ENV=( PROMPT_ENGINE=posh )
  check "it can come from the environment too" "$( prompt_state )" "p10k=no engine=posh posh=1"
  EXTRA_ENV=()
}

test_prompt_engine_installs () {
  new_home
  rm -rf "${H}/.oh-my-posh"
  local inst="${TMP}/posh-install.sh"
  print -r -- "echo installer-ran >> ${LOG}; mkdir -p ${H}/.oh-my-posh" > "${inst}"
  EXTRA_ENV=( POSH_INSTALL_URL="file://${inst}" ); : > "${LOG}"
  run > /dev/null 2>&1
  check "powerlevel10k users never get oh-my-posh installed" "$( grep -c installer-ran "${LOG}" )" "0"
  EXTRA_ENV=( POSH_INSTALL_URL="file://${inst}" PROMPT_ENGINE=posh ); : > "${LOG}"
  run > /dev/null 2>&1
  check "but it is installed when it is the engine" "$( grep -c installer-ran "${LOG}" )" "1"
  EXTRA_ENV=()
}

test_prompt_engine_switches () {
  new_home
  local sw
  for sw in -E --prompt --engine; do
    EXTRA_ENV=(); : > "${LOG}"
    run ${sw} posh > /dev/null 2>&1
    check "${sw} posh sets up oh-my-posh for that run" "$( calls 'oh-my-posh init zsh' )" "1"
  done
  : > "${LOG}"; run -o > /dev/null 2>&1
  check "-o still installs and sets up oh-my-posh" "$( calls 'oh-my-posh init zsh' )" "1"
  : > "${LOG}"; run -T > /dev/null 2>&1
  check "-T does the p10k setup and not oh-my-posh" "$( calls 'oh-my-posh' )" "0"
  : > "${LOG}"; run -A --dryrun > /dev/null 2>&1
  check "-A (do all) follows the engine: no oh-my-posh for a p10k user" "$( calls 'oh-my-posh' )" "0"
  : > "${LOG}"; run -A -E posh > /dev/null 2>&1
  check "-A -E posh: oh-my-posh, whatever order they are given in" "$( calls 'oh-my-posh init zsh' )" "1"
  : > "${LOG}"; run -E posh -A > /dev/null 2>&1
  check "-E posh -A: the same" "$( calls 'oh-my-posh init zsh' )" "1"
  check "-E without a name is an error" "$( run -E > /dev/null 2>&1; echo $? | awk '{print ($1 != 0) ? "error" : "ok"}' )" "error"
}

test_prompt_engine_in_lists () {
  new_home
  print -r -- "zinit () { print -r -- \"zinit \$*\" >> ${LOG}; }" > "${H}/.zinit/zinit.zsh"
  local turbo engine
  for turbo in true false; do
    for engine in p10k posh none; do
      : > "${LOG}"
      EXTRA_ENV=( ZINIT_TURBO="${turbo}" PROMPT_ENGINE="${engine}" )
      run --zinit > /dev/null 2>&1
      check "turbo=${turbo} engine=${engine}: powerlevel10k plugin $( [[ ${engine} == p10k ]] && echo loads || echo is not loaded )" "$( grep -c 'zinit light romkatv/powerlevel10k' "${LOG}" )" "$( [[ ${engine} == p10k ]] && echo 1 || echo 0 )"
    done
  done
  EXTRA_ENV=()
}

test_doctor_prompt_engine () {
  healthy_home
  local out
  out=$( run --doctor 2>&1 )
  check "doctor names the engine" "$( print -r -- "${out}" | grep -c 'ok.*prompt engine: p10k' )" "1"
  check "and does not ask for oh-my-posh when it is not the engine" "$( print -r -- "${out}" | grep -c 'oh-my-posh' )" "0"
  rm -rf "${H}/.oh-my-posh"
  mv "${STUBS}/oh-my-posh" "${TMP}/omp.stub"
  EXTRA_ENV=( PROMPT_ENGINE=posh )
  out=$( run --doctor 2>&1 )
  mv "${TMP}/omp.stub" "${STUBS}/oh-my-posh"
  check "with posh as the engine a missing oh-my-posh is reported" "$( print -r -- "${out}" | grep -c 'warn.*oh-my-posh' )" "1"
  EXTRA_ENV=( DO_POSH_CHECK=true )
  out=$( run --doctor 2>&1 )
  check "doctor warns when oh-my-posh is switched on alongside p10k (two prompts fighting)" "$( print -r -- "${out}" | grep -c 'warn.*two prompt engines' )" "1"
  EXTRA_ENV=()
}

test_update_files () {
  new_home; make_release 9.9.9; UPDATE_ENV=()
  local out live="${TMP}/live/ussuri.zsh" files="${H}/.ussuri/files"
  print -r -- "my own list" > "${files}/zinit/local.zsh"
  print -r -- "my own package" > "${files}/packages/local.brew"
  out=$( run_update )
  check "the script is replaced" "$( grep -m1 '^# Version:' "${live}" | awk '{print $3}' )" "9.9.9"
  check "a file that is new in the release is added" "$( cat "${files}/zinit/brandnew.zsh" 2> /dev/null )" "# a list that did not exist before"
  check "a changed list is updated" "$( grep -c '^a-new-package$' "${files}/packages/macos.brew" )" "1"
  local kept
  kept=( "${H}"/.ussuri/files.bak/*/packages/macos.brew(N) )
  check "and the copy it replaced is kept, not lost" "$( grep -c '^a-new-package$' "${kept[1]}" 2> /dev/null )" "0"
  check "an unchanged list is not touched or backed up" "$( ls "${H}"/.ussuri/files.bak/*/packages/ubuntu.apt 2> /dev/null | wc -l | tr -d ' ' )" "0"
  check "your local files are never touched" "$( cat "${files}/zinit/local.zsh" "${files}/packages/local.brew" | tr '\n' ',' )" "my own list,my own package,"
  check "it says what it did" "$( print -r -- "${out}" | grep -c -E 'Updated [0-9]+ supporting files' )" "1"
}

test_update_dryrun () {
  new_home; make_release 9.9.9; UPDATE_ENV=()
  local before after out
  before=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  out=$( run_update --dryrun )
  after=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  check "--dryrun changes nothing in the home directory" "${after}" "${before}"
  check "nor the script" "$( grep -m1 '^# Version:' "${TMP}/live/ussuri.zsh" | awk '{print $3}' )" "$( grep -m1 '^# Version:' "${SRC}" | awk '{print $3}' )"
}

test_update_refusals () {
  local out ver
  ver=$( grep -m1 '^# Version:' "${SRC}" | awk '{print $3}' )
  # An archive that tries to write outside the target
  new_home; make_release 9.9.9; UPDATE_ENV=()
  python3 - "${TMP}/rel.tgz" << 'EOF'
import sys, tarfile, io
with tarfile.open(sys.argv[1], 'w:gz') as t:
    for name in ('ussuri-main/ussuri.zsh', '../escaped'):
        data = b'# Version: 9.9.9\n'
        i = tarfile.TarInfo(name); i.size = len(data); t.addfile(i, io.BytesIO(data))
EOF
  out=$( run_update )
  check "an archive with a path that escapes is refused" "$( print -r -- "${out}" | grep -c -i 'unsafe' )" "1"
  check "and nothing is changed" "$( grep -m1 '^# Version:' "${TMP}/live/ussuri.zsh" | awk '{print $3}' )" "${ver}"
  check "and nothing was written outside" "$( [[ -e "${TMP}/escaped" || -e "${TMP}/../escaped" ]] && echo written || echo safe )" "safe"
  # A script that does not parse
  new_home; make_release 9.9.9; UPDATE_ENV=()
  print -r -- 'if [ then' >> "${TMP}/rel/ussuri-main/ussuri.zsh"
  tar -czf "${TMP}/rel.tgz" -C "${TMP}/rel" ussuri-main
  out=$( run_update )
  check "a release whose script does not parse is refused" "$( print -r -- "${out}" | grep -c 'failed validation' )" "1"
  check "with the files left alone too" "$( [[ -e "${H}/.ussuri/files/zinit/brandnew.zsh" ]] && echo changed || echo untouched )" "untouched"
  # A pinned checksum that does not match
  new_home; make_release 9.9.9
  UPDATE_ENV=( UPDATE_SHA256=0000000000000000000000000000000000000000000000000000000000000000 )
  out=$( run_update )
  check "a wrong UPDATE_SHA256 is refused" "$( print -r -- "${out}" | grep -c -i 'checksum' )" "1"
  check "and nothing is changed" "$( grep -m1 '^# Version:' "${TMP}/live/ussuri.zsh" | awk '{print $3}' )" "${ver}"
  # The right one
  local good
  good=$( shasum -a 256 "${TMP}/rel.tgz" 2> /dev/null || sha256sum "${TMP}/rel.tgz" )
  UPDATE_ENV=( UPDATE_SHA256="${good%% *}" )
  out=$( run_update )
  check "the right UPDATE_SHA256 is accepted" "$( grep -m1 '^# Version:' "${TMP}/live/ussuri.zsh" | awk '{print $3}' )" "9.9.9"
  UPDATE_ENV=()
}

test_update_script_checksum () {
  local out ver sum
  ver=$( grep -m1 '^# Version:' "${SRC}" | awk '{print $3}' )
  new_home; make_release 9.9.9
  sum=$( shasum -a 256 "${TMP}/rel/ussuri-main/ussuri.zsh" 2> /dev/null || sha256sum "${TMP}/rel/ussuri-main/ussuri.zsh" )
  sum="${sum%% *}"
  UPDATE_ENV=( SCRIPT_SHA256=0000000000000000000000000000000000000000000000000000000000000000 )
  out=$( run_update )
  check "a wrong SCRIPT_SHA256 is refused" "$( print -r -- "${out}" | grep -c 'Checksum mismatch for the downloaded script' )" "1"
  check "and the script is not replaced" "$( grep -m1 '^# Version:' "${TMP}/live/ussuri.zsh" | awk '{print $3}' )" "${ver}"
  check "nor the files" "$( [[ -e "${H}/.ussuri/files/zinit/brandnew.zsh" ]] && echo changed || echo untouched )" "untouched"
  UPDATE_ENV=( SCRIPT_SHA256="${(U)sum}" )
  out=$( run_update )
  check "the right one is accepted (in either case)" "$( grep -m1 '^# Version:' "${TMP}/live/ussuri.zsh" | awk '{print $3}' )" "9.9.9"
  check "and the checksum of what was installed is shown" "$( print -r -- "${out}" | grep -c "script sha256 ${sum}" )" "1"
  # the script alone, when the archive can't be fetched, is checked too
  new_home; make_release 9.9.9
  RELEASE_ENV=( SCRIPT_URL="file://${TMP}/rel/ussuri-main/ussuri.zsh" UPDATE_URL="file://${TMP}/no-such.tgz" )
  UPDATE_ENV=( SCRIPT_SHA256=0000000000000000000000000000000000000000000000000000000000000000 )
  out=$( run_update )
  check "also when only the script was fetched" "$( print -r -- "${out}" | grep -c 'Checksum mismatch for the downloaded script' )" "1"
  UPDATE_ENV=()
}

test_rollback_update () {
  new_home; make_release 9.9.9; UPDATE_ENV=()
  local out live="${TMP}/live/ussuri.zsh" files="${H}/.ussuri/files" ver
  ver=$( grep -m1 '^# Version:' "${SRC}" | awk '{print $3}' )
  out=$( run_update --dryrun )
  out=$( run_update )
  check "after --update the script is the new one" "$( grep -m1 '^# Version:' "${live}" | awk '{print $3}' )" "9.9.9"
  check "and the changed list is the new one" "$( grep -c '^a-new-package$' "${files}/packages/macos.brew" )" "1"
  out=$( ( SCRIPT="${live}"; run --backups 2>&1 ) )
  check "--backups mentions the copy --update kept" "$( print -r -- "${out}" | grep -c 'rollback update puts the newest back' )" "1"
  sleep 1
  check "--rollback update says what it restored" "$( ( SCRIPT="${live}"; run --rollback update 2>&1 ) | grep -c 'Restored' )" "1"
  check "the script is the old one again" "$( grep -m1 '^# Version:' "${live}" | awk '{print $3}' )" "${ver}"
  check "and the list it replaced is back" "$( grep -c '^a-new-package$' "${files}/packages/macos.brew" )" "0"
  check "a file the update added is left" "$( [[ -e "${files}/zinit/brandnew.zsh" ]] && echo left || echo removed )" "left"
  # the rollback is itself undoable: the 9.9.9 script it replaced was kept, and is the newest copy now
  check "the script it replaced was kept" "$( grep -l -m1 '^# Version: 9.9.9' "${H}"/.ussuri/ussuri.zsh.* 2> /dev/null | wc -l | tr -d ' ' )" "1"
  sleep 1
  ( SCRIPT="${live}"; run --rollback update > /dev/null 2>&1 )
  check "so doing it again goes forward to it" "$( grep -m1 '^# Version:' "${live}" | awk '{print $3}' )" "9.9.9"
  # no update yet, nothing to roll back
  new_home
  out=$( ( SCRIPT="${live}"; run --rollback update 2>&1 ) )
  check "with no update done it says so, and changes nothing" "$( print -r -- "${out}" | grep -c 'has not replaced' )" "1"
}

# A bundle made by hand, for the refusals: python writes entries of the given kinds. NAME:KIND where KIND is file,
# dir, symlink or hardlink; the first entry is always a valid MANIFEST unless the word nomanifest is given

make_bundle () {
  local out="$1"; shift
  python3 - "${out}" "$@" << 'PYEOF'
import sys, tarfile, io
out = sys.argv[1]
with tarfile.open(out, 'w:gz') as t:
    if 'nomanifest' not in sys.argv[2:]:
        data = b'ussuri-export 1\nversion 9.9.9\nmachine elsewhere\n'
        i = tarfile.TarInfo('MANIFEST'); i.size = len(data); t.addfile(i, io.BytesIO(data))
    for arg in sys.argv[2:]:
        if arg == 'nomanifest': continue
        name, kind = arg.rsplit(':', 1)
        i = tarfile.TarInfo(name)
        if kind == 'dir':
            i.type = tarfile.DIRTYPE; t.addfile(i)
        elif kind == 'symlink':
            i.type = tarfile.SYMTYPE; i.linkname = '/etc/passwd'; t.addfile(i)
        elif kind == 'hardlink':
            i.type = tarfile.LNKTYPE; i.linkname = '/etc/passwd'; t.addfile(i)
        else:
            data = b'x\n'; i.size = len(data); t.addfile(i, io.BytesIO(data))
PYEOF
}

test_export_import () {
  new_home
  make_dotfiles
  local u="${H}/.ussuri" out b="${TMP}/b.tgz" list
  print -r -- "PROMPT_TOP_ELEMENTS='context'" > "${u}/config"
  mkdir -p "${u}/profiles/work" "${u}/hosts/box" "${u}/files/packages/hosts/box"
  print -r -- "DO_VERBOSE=false" > "${u}/profiles/work/local.config"
  print -r -- "MACHINE_VAR=1" > "${u}/hosts/box/local.config"
  print -r -- "my own package" > "${u}/files/packages/local.brew"
  print -r -- "host package" > "${u}/files/packages/hosts/box/local.brew"
  print -r -- "my own plugin" > "${u}/files/zinit/local.zsh"
  print -r -- "my p10k" >> "${H}/.p10k.zsh"
  print -r -- "x" > "${u}/files/zinit/local.zsh.tmp.1"
  : > "${u}/defaults.journal"; mkdir -p "${u}/cache"; print -r -- "c" > "${u}/cache/x"
  rm -f "${b}"
  out=$( run --export "${b}" 2>&1 )
  check "--export writes the bundle" "$( [[ -s "${b}" ]] && echo written )" "written"
  check "readable by you alone" "$( ls -l "${b}" | cut -c1-10 )" "-rw-------"
  check "and says to keep it private" "$( print -r -- "${out}" | grep -c 'keep it to yourself' )" "1"
  list=$( tar -tzf "${b}" | sed 's|^\./||' | sort )
  check "it holds the config, the layers, the local lists and the dotfiles" "$( print -r -- "${list}" | grep -c -x -E 'config|profiles/work/local.config|hosts/box/local.config|files/packages/local.brew|files/packages/hosts/box/local.brew|files/zinit/local.zsh|dotfiles/common/.gitconfig|dotfiles/hosts/box/.hostonly|HOME/.p10k.zsh|MANIFEST' )" "10"
  check "not what the release owns" "$( print -r -- "${list}" | grep -c -E 'files/zinit/zinit.zsh|files/packages/macos.brew' )" "0"
  check "nor the caches, journals and half written files" "$( print -r -- "${list}" | grep -c -E 'cache|journal|\.tmp\.' )" "0"
  out=$( run --export "${b}" 2>&1 )
  check "it will not replace a file that is there" "$( print -r -- "${out}" | grep -c 'already exists' )" "1"
  out=$( run --export "${b}" --force 2>&1 )
  check "unless forced" "$( print -r -- "${out}" | grep -c '^Wrote' )" "1"
  out=$( cd "${TMP}" && run --export 2>&1 )
  check "with no name it makes one from the machine and the date" "$( ls "${TMP}"/ussuri-export-*.tgz 2> /dev/null | wc -l | tr -d ' ' )" "1"
  rm -f "${TMP}"/ussuri-export-*.tgz
  out=$( run --export "${TMP}/dry.tgz" --dryrun 2>&1 )
  check "--dryrun lists the files and writes nothing" "$( [[ -e "${TMP}/dry.tgz" ]] && echo written || echo none ):$( print -r -- "${out}" | grep -c 'files/packages/local.brew' )" "none:1"
  # the new machine
  new_home
  out=$( run --import "${b}" --dryrun 2>&1 )
  check "--import --dryrun says what it would do" "$( print -r -- "${out}" | grep -c -E 'Would import b.tgz .*: [0-9]+ new' )" "1"
  check "and changes nothing" "$( [[ -e "${H}/.ussuri/config" ]] && echo changed || echo untouched )" "untouched"
  out=$( run --import "${b}" 2>&1 )
  check "--import puts the files back" "$( cat "${u}/config" "${u}/files/packages/local.brew" "${u}/dotfiles/common/.gitconfig" | tr '\n' ',' )" "PROMPT_TOP_ELEMENTS='context',my own package,common gitconfig,"
  check "the layers too" "$( cat "${u}/profiles/work/local.config" "${u}/hosts/box/local.config" "${u}/files/packages/hosts/box/local.brew" | tr '\n' ',' )" "DO_VERBOSE=false,MACHINE_VAR=1,host package,"
  check "the config is readable by you alone" "$( ls -l "${u}/config" | cut -c1-10 )" "-rw-------"
  check "your p10k config replaces the shipped one, which is kept" "$( grep -c 'my p10k' "${H}/.p10k.zsh" ):$( grep -rL 'my p10k' "${u}/import.bak" 2> /dev/null | wc -l | tr -d ' ' )" "1:1"
  check "it says what it did and what to do next" "$( print -r -- "${out}" | grep -c -E 'Imported b.tgz .*version .* from .*[0-9]+ new, [0-9]+ replaced' ):$( print -r -- "${out}" | grep -c 'Next: .*--dotfiles' )" "1:1"
  out=$( run --import "${b}" 2>&1 )
  check "doing it again changes nothing" "$( print -r -- "${out}" | grep -c ': 0 new, 0 replaced' )" "1"
  print -r -- "changed here" > "${u}/files/packages/local.brew"
  out=$( run --import "${b}" 2>&1 )
  check "a file that differs is replaced, and the old one kept" "$( cat "${u}/files/packages/local.brew" ):$( cat "${u}"/import.bak/*/files/packages/local.brew | tr -d '\n' )" "my own package:changed here"
  check "and it says where" "$( print -r -- "${out}" | grep -c 'it replaced are in' )" "1"
}

test_import_bundle_from_macos () {
  # tests/fixtures/export-macos.tgz was made by --export on macOS (BSD tar, COPYFILE_DISABLE set). Importing it on any
  # host (the Ubuntu runner has GNU tar) checks a bundle from the other tar, and that the names in it pass the import
  new_home
  local b="${TMP}/macos.tgz" out
  cp "${ROOT}/tests/fixtures/export-macos.tgz" "${b}"
  out=$( run --import "${b}" --dryrun 2>&1 ); check "a bundle from macOS passes the import check (dry run)" "$( print -r -- "${out}" | grep -c -i 'error' )" "0"
  check "and the dry run names the version and machine it was made on (the MANIFEST is read)" "$( print -r -- "${out}" | grep -c -E 'Would import macos.tgz \(version [0-9.]+ from fixture\): [0-9]+ new, [0-9]+ replaced' )" "1"
  out=$( run --import "${b}" 2>&1 )
  check "importing it puts the config back" "$( grep -c "PROMPT_TOP_ELEMENTS='context'" "${H}/.ussuri/config" )" "1"
  check "and the layer files" "$( grep -c 'MACHINE_VAR=1' "${H}/.ussuri/hosts/box/local.config" )" "1"
  check "and the local package list" "$( grep -c 'my own package' "${H}/.ussuri/files/packages/local.brew" )" "1"
  check "and the p10k config" "$( [[ -s "${H}/.p10k.zsh" ]] && echo yes )" "yes"
}

test_import_linux_bundle () {
  # The bundle the Ubuntu job makes with tests/make-bundle.zsh (GNU tar) and uploads: the cross-OS job sets LINUX_BUNDLE to
  # the downloaded file. Without it there is nothing to import, and this says so rather than passing
  if [[ -z "${LINUX_BUNDLE}" || ! -s "${LINUX_BUNDLE}" ]]; then
    print -r -- "  skip  no LINUX_BUNDLE (the cross-OS job sets it to the bundle the Ubuntu job made)"
    return 0
  fi
  new_home
  local b="${TMP}/linux.tgz" out
  cp "${LINUX_BUNDLE}" "${b}"
  out=$( run --import "${b}" 2>&1 )
  check "a bundle made on Linux (GNU tar) imports on macOS without an error" "$( print -r -- "${out}" | grep -c -i 'error' )" "0"
  check "the config comes back" "$( grep -c "PROMPT_TOP_ELEMENTS='context'" "${H}/.ussuri/config" )" "1"
  check "the local package list" "$( grep -c 'my own package' "${H}/.ussuri/files/packages/local.brew" )" "1"
  check "and the layer file" "$( grep -c 'MACHINE_VAR=1' "${H}/.ussuri/hosts/box/local.config" )" "1"
}

test_import_refusals () {
  new_home
  local u="${H}/.ussuri" out b="${TMP}/evil.tgz" before after
  before=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  make_bundle "${b}" "../escaped:file"
  out=$( run --import "${b}" 2>&1 )
  check "a name with .. is refused" "$( print -r -- "${out}" | grep -c 'does not belong in a bundle' )" "1"
  make_bundle "${b}" "/tmp/ussuri-test-absolute:file"
  out=$( run --import "${b}" 2>&1 )
  check "an absolute name" "$( print -r -- "${out}" | grep -c 'does not belong in a bundle' )" "1"
  make_bundle "${b}" ".zshrc:file"
  out=$( run --import "${b}" 2>&1 )
  check "a name that is not on the list (your .zshrc)" "$( print -r -- "${out}" | grep -c 'does not belong in a bundle' )" "1"
  make_bundle "${b}" "config:symlink"
  out=$( run --import "${b}" 2>&1 )
  check "a symbolic link" "$( print -r -- "${out}" | grep -c 'not a plain file or directory' )" "1"
  make_bundle "${b}" "dotfiles/x:hardlink"
  out=$( run --import "${b}" 2>&1 )
  check "a hard link" "$( print -r -- "${out}" | grep -c 'not a plain file or directory' )" "1"
  make_bundle "${b}" "config:file" nomanifest
  out=$( run --import "${b}" 2>&1 )
  check "a tar with no MANIFEST is not an export" "$( print -r -- "${out}" | grep -c 'not a ussuri export' )" "1"
  print -r -- "not a tar" > "${b}"
  out=$( run --import "${b}" 2>&1 )
  check "something that is not a tar" "$( print -r -- "${out}" | grep -c 'not a gzipped tar' )" "1"
  out=$( run --import "${TMP}/no-such.tgz" 2>&1 )
  check "a file that is not there" "$( print -r -- "${out}" | grep -c 'is not a file' )" "1"
  after=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  check "and none of them changed anything" "${after}" "${before}"
  check "or wrote outside" "$( [[ -e "${TMP}/escaped" || -e /tmp/ussuri-test-absolute ]] && echo written || echo safe )" "safe"
  make_bundle "${b}" "config:file"
  out=$( run --import "${b}" --export "${TMP}/x.tgz" 2>&1 )
  check "--export and --import together are refused" "$( print -r -- "${out}" | grep -c 'two jobs' )" "1"
  rm -rf "${H}/.ussuri" "${H}/.p10k.zsh"; mkdir -p "${H}/.ussuri"
  out=$( run --export "${TMP}/empty.tgz" 2>&1 )
  check "with nothing of yours there is nothing to export" "$( print -r -- "${out}" | grep -c 'nothing of yours' )" "1"
}

# A git repository of dotfiles in the layout the dotfiles directory has, to clone from (file://, as the tests
# must not use the network)

make_dotfiles_repo () {
  local repo="${TMP}/dotrepo"
  rm -rf "${repo}"
  git init -q "${repo}" && git -C "${repo}" config user.email t@t && git -C "${repo}" config user.name t
  mkdir -p "${repo}/common"
  print -r -- "first gitconfig" > "${repo}/common/.testrc"
  git -C "${repo}" add -A; git -C "${repo}" commit -qm one; git -C "${repo}" tag v1
  print -r -- "second gitconfig" > "${repo}/common/.testrc"
  git -C "${repo}" commit -qam two
  DOTREPO_URL="file://${repo}"
}

# Source the script as an interactive login shell (a login shell is where the background sync starts)

dotfiles_login () {
  env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1' zsh "${SCRIPT}" 2> /dev/null
}

wait_for_dotfiles_sync () {
  local i
  for i in {1..${1:-40}}; do
    [[ -f "${H}/.ussuri/dotfiles.sync" ]] && return 0
    sleep 0.2
  done
  return 1
}

test_dotfiles_repo () {
  new_home; make_dotfiles_repo
  local out d="${H}/.ussuri/dotfiles"
  EXTRA_ENV=( DOTFILES_REPO="${DOTREPO_URL}" )
  out=$( run --dotfiles --dryrun 2>&1 )
  check "--dryrun says it would clone, and does not" "$( print -r -- "${out}" | grep -c 'would clone' ):$( [[ -e "${d}" ]] && echo cloned || echo none )" "1:none"
  out=$( run --dotfiles 2>&1 )
  check "--dotfiles clones the repository first" "$( cat "${d}/common/.testrc" )" "second gitconfig"
  check "says so" "$( print -r -- "${out}" | grep -c 'dotfiles: cloned' )" "1"
  check "and links what is in it" "$( readlink "${H}/.testrc" )" "${d}/common/.testrc"
  git -C "${TMP}/dotrepo" tag -f v2 > /dev/null 2>&1
  print -r -- "third gitconfig" > "${TMP}/dotrepo/common/.testrc"; print -r -- "new" > "${TMP}/dotrepo/common/.newfile"
  git -C "${TMP}/dotrepo" add -A; git -C "${TMP}/dotrepo" commit -qm three
  out=$( run --dotfiles 2>&1 )
  check "the next time it pulls what changed" "$( cat "${d}/common/.testrc" )" "third gitconfig"
  check "so an existing link shows the change, and a new file is linked" "$( cat "${H}/.testrc" ):$( readlink "${H}/.newfile" )" "third gitconfig:${d}/common/.newfile"
  check "and says it is up to date" "$( print -r -- "${out}" | grep -c 'up to date with' )" "1"
  # local changes are never pulled over
  print -r -- "mine" >> "${d}/common/.testrc"
  print -r -- "fourth gitconfig" > "${TMP}/dotrepo/common/.testrc"; git -C "${TMP}/dotrepo" commit -qam four
  out=$( run --dotfiles 2>&1 )
  check "changes that are not committed are not pulled over" "$( print -r -- "${out}" | grep -c 'not committed, not pulling' ):$( grep -c mine "${d}/common/.testrc" )" "1:1"
  git -C "${d}" checkout -q -- .
  # a pin
  EXTRA_ENV=( DOTFILES_REPO="${DOTREPO_URL}" DOTFILES_REF=v1 )
  out=$( run --dotfiles 2>&1 )
  check "DOTFILES_REF keeps it on that tag" "$( cat "${d}/common/.testrc" ):$( print -r -- "${out}" | grep -c 'at v1' )" "first gitconfig:1"
  # a different remote, and a directory that is not a clone
  EXTRA_ENV=( DOTFILES_REPO="file://${TMP}/other-repo" )
  out=$( run --dotfiles 2>&1 )
  check "a clone of another repository is left alone" "$( print -r -- "${out}" | grep -c 'not file://.*leaving it alone' )" "1"
  new_home; make_dotfiles
  EXTRA_ENV=( DOTFILES_REPO="${DOTREPO_URL}" )
  out=$( run --dotfiles 2>&1 )
  check "so is a dotfiles directory that is not a clone" "$( print -r -- "${out}" | grep -c 'is not a clone, leaving it alone' ):$( cat "${H}/.ussuri/dotfiles/common/.gitconfig" )" "1:common gitconfig"
  EXTRA_ENV=()
}

test_dotfiles_repo_urls () {
  new_home
  local out marker="${TMP}/ext-ran" url
  for url in "ext::sh -c touch% ${marker}" 'https://x/y;touch z' 'http://insecure.example/r' 'ftp://x/y' '-oProxyCommand=x' 'https://x/y z'; do
    rm -f "${marker}"
    EXTRA_ENV=( DOTFILES_REPO="${url}" )
    out=$( run --dotfiles 2>&1 )
    check "a URL that is not https, ssh or file is refused: ${url}" "$( print -r -- "${out}" | grep -c 'is not an https://' ):$( [[ -e "${marker}" ]] && echo ran || echo safe ):$( [[ -e "${H}/.ussuri/dotfiles" ]] && echo cloned || echo none )" "1:safe:none"
  done
  for url in 'https://github.com/someone/dotfiles.git' 'ssh://git@host/path.git' 'git@github.com:someone/dotfiles.git' 'file:///tmp/x'; do
    load_function dotfiles_repo_url_ok
    check "${url} is accepted" "$( dotfiles_repo_url_ok "${url}" && echo yes )" "yes"
  done
  EXTRA_ENV=()
}

test_dotfiles_repo_login () {
  new_home; make_dotfiles_repo
  local d="${H}/.ussuri/dotfiles" before after
  EXTRA_ENV=()
  dotfiles_login; sleep 1
  check "with no DOTFILES_REPO a login does not clone anything" "$( [[ -e "${d}" ]] && echo cloned || echo none )" "none"
  EXTRA_ENV=( DOTFILES_REPO="${DOTREPO_URL}" )
  check "a login that is not interactive does not sync (run --dotfiles)" "$( run --version > /dev/null 2>&1; [[ -e "${d}" ]] && echo cloned || echo none )" "none"
  dotfiles_login
  wait_for_dotfiles_sync
  check "an interactive login clones it in the background" "$( cat "${d}/common/.testrc" 2> /dev/null )" "second gitconfig"
  check "and records the result for --doctor" "$( cut -d' ' -f2 "${H}/.ussuri/dotfiles.sync" 2> /dev/null )" "ok"
  check "with a stamp, so the next login within a day does nothing" "$( [[ -f "${H}/.ussuri/dotfiles.sync.stamp" ]] && echo yes )" "yes"
  print -r -- "third gitconfig" > "${TMP}/dotrepo/common/.testrc"; git -C "${TMP}/dotrepo" commit -qam three
  dotfiles_login; sleep 2
  check "and does not look again" "$( cat "${d}/common/.testrc" )" "second gitconfig"
  touch -t "$( date -v-2d +%Y%m%d%H%M 2> /dev/null || date -d '2 days ago' +%Y%m%d%H%M )" "${H}/.ussuri/dotfiles.sync.stamp"
  rm -f "${H}/.ussuri/dotfiles.sync"
  dotfiles_login
  wait_for_dotfiles_sync
  check "a day later it pulls" "$( cat "${d}/common/.testrc" )" "third gitconfig"
  # a login does not wait for it
  rm -f "${H}/.ussuri/dotfiles.sync"; touch -t "$( date -v-2d +%Y%m%d%H%M 2> /dev/null || date -d '2 days ago' +%Y%m%d%H%M )" "${H}/.ussuri/dotfiles.sync.stamp"
  stub git "sleep 3; exec ${REAL_GIT} \"\$@\""
  zmodload zsh/datetime 2> /dev/null
  local t0=$EPOCHREALTIME
  dotfiles_login
  check "and the login does not wait for it" "$( (( EPOCHREALTIME - t0 < 2.5 )) && echo quick || echo slow )" "quick"
  # The job makes several git calls of 3 seconds each. Wait for it to finish (it writes its result last): left running
  # it would land in the home directory of a later test, which is what made --drift look as if it wrote a file
  wait_for_dotfiles_sync 200
  make_stubs
  EXTRA_ENV=()
}

test_doctor_dotfiles_repo () {
  healthy_home; make_dotfiles_repo
  local out
  out=$( run --doctor 2>&1 )
  check "doctor says nothing about a repository that is not set" "$( print -r -- "${out}" | grep -c 'Dotfiles repository' )" "0"
  EXTRA_ENV=( DOTFILES_REPO="${DOTREPO_URL}" )
  out=$( run --doctor 2>&1 )
  check "it says it has not been synced yet" "$( print -r -- "${out}" | grep -c 'ok.*not synced yet' )" "1"
  print -r -- "$( date +%s ) ok up to date" > "${H}/.ussuri/dotfiles.sync"
  out=$( run --doctor 2>&1 )
  check "after a sync, what it said and when" "$( print -r -- "${out}" | grep -c -E 'ok.*: up to date \([0-9]+ hours ago\)' )" "1"
  print -r -- "$( date +%s ) failed could not fast forward" > "${H}/.ussuri/dotfiles.sync"
  out=$( run --doctor 2>&1 )
  check "after a failure, a warning with the reason" "$( print -r -- "${out}" | grep -c 'warn.*last sync failed.*could not fast forward' )" "1"
  EXTRA_ENV=( DOTFILES_REPO="ext::sh -c x" )
  out=$( run --doctor 2>&1 )
  check "a URL that is not allowed is a failure" "$( print -r -- "${out}" | grep -c 'FAIL.*DOTFILES_REPO is not an https' )" "1"
  EXTRA_ENV=()
}

test_update_archive_missing () {
  new_home; make_release 9.9.9
  RELEASE_ENV=( SCRIPT_URL="file://${TMP}/rel/ussuri-main/ussuri.zsh" UPDATE_URL="file://${TMP}/no-such.tgz" ); UPDATE_ENV=()
  local out
  out=$( run_update )
  check "if the archive can't be fetched the script alone is still updated" "$( grep -m1 '^# Version:' "${TMP}/live/ussuri.zsh" | awk '{print $3}' )" "9.9.9"
  check "and it says the files were not" "$( print -r -- "${out}" | grep -c -i 'supporting files were not updated' )" "1"
}

test_local_zinit () {
  new_home
  print -r -- "zinit () { print -r -- \"zinit \$*\" >> ${LOG}; }" > "${H}/.zinit/zinit.zsh"
  printf '%s\n' '# my extras' 'zinit light someone/their-plugin' > "${H}/.ussuri/files/zinit/local.zsh"
  : > "${LOG}"
  run --zinit > /dev/null 2>&1
  check "plugins in zinit/local.zsh are loaded" "$( grep -c 'zinit light someone/their-plugin' "${LOG}" )" "1"
  check "after the shipped list, not before" "$( grep -n -E 'zsh-syntax-highlighting|their-plugin' "${LOG}" | sed -E 's/.*(zsh-syntax-highlighting|their-plugin).*/\1/' | tr '\n' ' ' )" "zsh-syntax-highlighting their-plugin "
  rm "${H}/.ussuri/files/zinit/local.zsh"; : > "${LOG}"
  run --zinit > /dev/null 2>&1
  check "without the file nothing extra happens" "$( grep -c 'their-plugin' "${LOG}" )" "0"
}

test_local_packages () {
  new_home
  grep -v -E '^(ansible|autoconf)$' "${ROOT}/files/packages/macos.brew" | sed 's#.*/##' > "${TMP}/installed.txt"
  print -r -- "my-extra-tool" > "${H}/.ussuri/files/packages/local.brew"
  printf '%s\n' "# a comment" "ansible" >> "${H}/.ussuri/files/packages/local.brew"
  print -r -- "git" > "${H}/.ussuri/brew.list"; cat "${TMP}/installed.txt" "${TMP}/shipped-casks.txt" > "${H}/.ussuri/brew.list"
  local out
  out=$( run -P --dryrun --verbose 2>&1 | grep -E 'Executing: +brew install' | sed 's/.*install //' | sort | tr '\n' ' ' )
  check "packages in packages/local.<ext> are added to the shipped list" "${out}" "ansible autoconf my-extra-tool "
  : > "${LOG}"
  sed 's#.*/##' "${ROOT}/files/packages/macos.brew" "${TMP}/shipped-casks.txt" > "${H}/.ussuri/brew.list"; print -r -- "my-extra-tool" >> "${H}/.ussuri/brew.list"
  run -P > /dev/null 2>&1
  check "once everything is installed a stamp is saved" "$( [[ -f "${H}/.ussuri/macos.brew.sum" ]] && echo stamped || echo none )" "stamped"
  : > "${LOG}"
  print -r -- "another-new-tool" >> "${H}/.ussuri/files/packages/local.brew"
  EXTRA_ENV=( DO_PACKAGE_CHECK=true )
  run --verbose 2>&1 | grep -c 'Installing package another-new-tool' | awk '{print ($1 > 0) ? "yes" : "no"}' > "${TMP}/relogin"
  EXTRA_ENV=()
  check "a login notices the local list changed (it is part of the checksum)" "$( cat "${TMP}/relogin" )" "yes"
}

test_doctor_local () {
  healthy_home
  local out
  out=$( run --doctor 2>&1 )
  check "doctor says nothing about local files when there are none" "$( print -r -- "${out}" | grep -c -i 'local' )" "0"
  printf '%s\n' "zinit light a/b" "zinit light c/d" > "${H}/.ussuri/files/zinit/local.zsh"
  printf '%s\n' "x" "y" "z" > "${H}/.ussuri/files/packages/local.brew"
  out=$( run --doctor 2>&1 )
  check "doctor counts the extra plugin lines" "$( print -r -- "${out}" | grep -c 'ok.*local plugin list.*2' )" "1"
  check "and the extra packages" "$( print -r -- "${out}" | grep -c 'ok.*local package list.*3' )" "1"
}

test_journal_encoding () {
  load_function journal_field
  load_function journal_unfield
  local v enc
  for v in "plain" "with space" "it's \"quoted\"" $'tab\there' $'new\nline' 'back\slash $HOME `x`' "unicode é 日本" "" "|pipe|" "~tilde" "#hash"; do
    enc=$( journal_field "${v}" )
    check "round trip [${v//$'\n'/\\n}]" "$( journal_unfield "${enc}" )" "${v}"
    [[ "${enc}" == *$'\t'* || "${enc}" == *$'\n'* ]] && bad "an encoded field has a tab or newline in it: ${enc}"
  done
}

test_defaults_journal () {
  new_home; use_typed_defaults; seed_defaults
  sort "${DEFAULTS_DB}" > "${TMP}/before.txt"
  : > "${LOG}"
  EXTRA_ENV=( "${UNDO_ENV[@]}" )
  run --defaults > /dev/null 2>&1
  local writes noop
  writes=$( calls 'defaults write' )
  noop=$( grep -c 'defaults write com.apple.addressbook' "${LOG}" )
  check "the journal records exactly the writes that took effect" "$( journal_lines )" "$(( writes - noop ))"
  check "and not the one that was silently ignored (it never changed anything)" "$( grep -c 'addressbook' "${H}/.ussuri/defaults.journal" )" "0"
  local out
  out=$( run --defaults-undo list 2>&1 )
  check "the run is listed, with how many settings it changed" "$( print -r -- "${out}" | grep -c -E "^ +1 +[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} +$(( writes - noop )) settings" )" "1"
  : > "${LOG}"; sort "${DEFAULTS_DB}" > "${TMP}/applied.txt"
  run --defaults > /dev/null 2>&1
  check "a second apply with nothing to change adds nothing" "$( journal_lines )" "$(( writes - noop ))"
  EXTRA_ENV=()
  use_plain_defaults
}

test_defaults_undo () {
  new_home; use_typed_defaults; seed_defaults
  sort "${DEFAULTS_DB}" > "${TMP}/before.txt"
  EXTRA_ENV=( "${UNDO_ENV[@]}" )
  run --defaults > /dev/null 2>&1
  : > "${LOG}"
  run --defaults-undo > /dev/null 2>&1
  sort "${DEFAULTS_DB}" > "${TMP}/after.txt"
  check "undo puts every setting back exactly as it was (value, type and unset)" "$( diff "${TMP}/before.txt" "${TMP}/after.txt" > /dev/null && echo identical || echo DIFFERENT )" "identical"
  check "settings that were not set before are deleted, not written as empty" "$( [[ $( calls 'defaults delete' ) -gt 90 ]] && echo yes || echo no )" "yes"
  check "a bool that was off is written back as a bool" "$( grep -c 'defaults write com.apple.finder ShowPathbar -bool false' "${LOG}" )" "1"
  check "an integer as an integer, a float as a float, a string with quotes intact" "$( grep -c -E 'tilesize -int 48|autohide-time-modifier -float 0.25|location -string' "${LOG}" )" "3"
  check "the Dock is restarted so the old settings show" "$( calls 'killall Dock' )" "1"
  local out
  out=$( run --defaults-undo 2>&1 ); local rc=$?
  check "the run is then marked as undone, so a second undo has nothing left" "${rc}:$( print -r -- "${out}" | grep -c 'Nothing to undo' )" "1:1"
  EXTRA_ENV=()
  use_plain_defaults
}

test_defaults_undo_changed_since () {
  new_home; use_typed_defaults; seed_defaults
  EXTRA_ENV=( "${UNDO_ENV[@]}" )
  run --defaults > /dev/null 2>&1
  # you change two settings yourself after the script applied them
  sed -i.bak 's/^com.apple.dock|tilesize|integer|.*/com.apple.dock|tilesize|integer|99/; s/^com.apple.finder|ShowPathbar|boolean|.*/com.apple.finder|ShowPathbar|boolean|0/' "${DEFAULTS_DB}"
  local out
  out=$( run --defaults-undo 2>&1 )
  check "a setting you changed since is left alone" "$( grep -c '^com.apple.dock|tilesize|integer|99$' "${DEFAULTS_DB}" )" "1"
  check "and the script says which ones and why" "$( print -r -- "${out}" | grep -c -E 'skipped.*tilesize.*changed since' )" "1"
  check "the rest are restored" "$( grep -c '^com.apple.screencapture|type|string|jpg$' "${DEFAULTS_DB}" )" "1"
  check "the summary counts what was skipped" "$( print -r -- "${out}" | grep -c -E 'Restored [0-9]+ of [0-9]+ settings.*2 skipped' )" "1"
  EXTRA_ENV=()
  use_plain_defaults
}

test_defaults_undo_runs () {
  new_home; use_typed_defaults; seed_defaults
  EXTRA_ENV=( "${UNDO_ENV[@]}" )
  run --defaults > /dev/null 2>&1
  sleep 1
  # something changes a setting, and a later apply puts it back: a second run in the journal
  sed -i.bak 's/^com.apple.dock|tilesize|integer|.*/com.apple.dock|tilesize|integer|40/' "${DEFAULTS_DB}"
  run --defaults > /dev/null 2>&1
  local out
  out=$( run --defaults-undo list 2>&1 )
  check "two runs are listed, newest first" "$( print -r -- "${out}" | grep -c -E '^ +[12] +[0-9]{4}-' )" "2"
  run --defaults-undo > /dev/null 2>&1
  check "undo goes back one run (the newest)" "$( grep -c '^com.apple.dock|tilesize|integer|40$' "${DEFAULTS_DB}" )" "1"
  check "and the other run is still there to undo" "$( run --defaults-undo list 2>&1 | grep -c -E '^ +1 +[0-9]{4}-' )" "1"
  # a number picks an older run
  new_home; use_typed_defaults; seed_defaults
  run --defaults > /dev/null 2>&1; sleep 1
  sed -i.bak 's/^com.apple.dock|tilesize|integer|.*/com.apple.dock|tilesize|integer|40/' "${DEFAULTS_DB}"
  run --defaults > /dev/null 2>&1
  run --defaults-undo 2 > /dev/null 2>&1
  check "a number picks an older run: --defaults-undo 2 undoes the first one" "$( grep -c '^com.apple.screencapture|type|string|jpg$' "${DEFAULTS_DB}" )" "1"
  check "-J is the short form, and a switch after it is still a switch" "$( run -J list -v 2>&1 | grep -c -E 'Information' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  EXTRA_ENV=()
  use_plain_defaults
}

test_menu_bar_spacing () {
  new_home; use_typed_defaults; seed_defaults
  EXTRA_ENV=( "${UNDO_ENV[@]}" )
  run --defaults > /dev/null 2>&1
  check "the menu bar spacing is 2 points by default" "$( grep -c '^NSGlobalDomain|NSStatusItemSpacing|integer|2$' "${DEFAULTS_DB}" )" "1"
  check "and the selection padding is 2 points by default" "$( grep -c '^NSGlobalDomain|NSStatusItemSelectionPadding|integer|2$' "${DEFAULTS_DB}" )" "1"
  check "SystemUIServer is restarted when they change" "$( calls 'killall SystemUIServer' )" "1"
  check "and the run can be undone like any other setting" "$( run --defaults-undo list 2>&1 | grep -c -E '^ +1 +[0-9]{4}-' )" "1"

  new_home; use_typed_defaults; seed_defaults
  EXTRA_ENV=( "${UNDO_ENV[@]}" MENU_BAR_SPACING=10 MENU_BAR_PADDING=0 )
  run --defaults > /dev/null 2>&1
  check "MENU_BAR_SPACING and MENU_BAR_PADDING change the values" "$( grep -c -E '^NSGlobalDomain\|NSStatusItem(Spacing\|integer\|10|SelectionPadding\|integer\|0)$' "${DEFAULTS_DB}" )" "2"

  new_home; use_typed_defaults; seed_defaults
  EXTRA_ENV=( "${UNDO_ENV[@]}" MENU_BAR_SPACING=wide )
  local out
  out=$( run --defaults 2>&1 )
  check "a spacing that is not a whole number is reported and the default is used" "$( print -r -- "${out}" | grep -c 'MENU_BAR_SPACING "wide" is not a whole number' )" "1"
  check "and the default is written" "$( grep -c '^NSGlobalDomain|NSStatusItemSpacing|integer|2$' "${DEFAULTS_DB}" )" "1"
  EXTRA_ENV=()
  use_plain_defaults
}

test_defaults_undo_details () {
  new_home; use_typed_defaults; seed_defaults
  EXTRA_ENV=( "${UNDO_ENV[@]}" )
  run --defaults > /dev/null 2>&1
  local out
  out=$( run --defaults-undo list 2>&1 )
  check "without --details the list has no per-setting lines" "$( print -r -- "${out}" | grep -c -F -- ' -> ' )" "0"
  out=$( run --defaults-undo list --details 2>&1 )
  check "--details shows the old value, type, new value and state of each setting" "$( print -r -- "${out}" | grep -c -F 'com.apple.dock tilesize: 48 (integer) -> 32 (as set)' )" "1"
  check "a boolean shows its old value as stored" "$( print -r -- "${out}" | grep -c -F 'com.apple.finder ShowPathbar: 0 (boolean) -> 1 (as set)' )" "1"
  check "a setting that was not set before shows not set" "$( print -r -- "${out}" | grep -c -F ' not set -> ' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  sed -i.bak 's/^com.apple.dock|tilesize|integer|.*/com.apple.dock|tilesize|integer|40/' "${DEFAULTS_DB}"
  out=$( run --defaults-undo list --details 2>&1 )
  check "a setting changed since the run says so, with the value it has now" "$( print -r -- "${out}" | grep -c -F 'tilesize: 48 (integer) -> 32 (changed since, now 40)' )" "1"
  check "--details changes nothing" "$( grep -c '^com.apple.dock|tilesize|integer|40$' "${DEFAULTS_DB}" )" "1"
  EXTRA_ENV=()
  use_plain_defaults
}

test_defaults_undo_safety () {
  new_home; use_typed_defaults; seed_defaults
  EXTRA_ENV=( "${UNDO_ENV[@]}" )
  local out rc
  out=$( run --defaults-undo 2>&1 ); rc=$?
  check "with no journal it says so and fails" "${rc}:$( print -r -- "${out}" | grep -c 'Nothing to undo' )" "1:1"
  run --defaults --dryrun > /dev/null 2>&1
  check "--dryrun apply records nothing" "$( [[ -e "${H}/.ussuri/defaults.journal" ]] && echo journal || echo none )" "none"
  command -v python3 > /dev/null 2>&1 && {
    run_on_tty n --defaults --confirm > /dev/null 2>&1
    check "declining every --confirm prompt records nothing (nothing was written)" "$( journal_lines )" "0"
  }
  run --defaults > /dev/null 2>&1
  sort "${DEFAULTS_DB}" > "${TMP}/applied.txt"; : > "${LOG}"
  run --defaults-undo --dryrun > /dev/null 2>&1
  sort "${DEFAULTS_DB}" > "${TMP}/after_dry.txt"
  check "--defaults-undo --dryrun changes nothing" "$( diff "${TMP}/applied.txt" "${TMP}/after_dry.txt" > /dev/null && echo identical || echo DIFFERENT )" "identical"
  check "and does not mark the run undone, so it can still be undone" "$( run --defaults-undo list 2>&1 | grep -c -E '^ +1 +[0-9]{4}-' )" "1"
  # a previous value that cannot be restored (an array): reported, and left as it is
  new_home; use_typed_defaults
  print -r -- "com.apple.dock|tilesize|array|(1,2)" >> "${DEFAULTS_DB}"
  run --defaults > /dev/null 2>&1
  out=$( run --defaults-undo 2>&1 )
  check "a value that was not a simple type is reported as not restorable" "$( print -r -- "${out}" | grep -c -E 'skipped.*tilesize.*array' )" "1"
  check "and left as the script set it" "$( grep -c '^com.apple.dock|tilesize|integer|32$' "${DEFAULTS_DB}" )" "1"
  EXTRA_ENV=()
  use_plain_defaults
}

test_doctor_defaults_journal () {
  healthy_home; use_typed_defaults; seed_defaults
  local out
  out=$( EXTRA_ENV=( "${UNDO_ENV[@]}" ); run --doctor 2>&1 )
  check "doctor says nothing about undo before anything was applied" "$( print -r -- "${out}" | grep -c -i 'undo' )" "0"
  ( EXTRA_ENV=( "${UNDO_ENV[@]}" ); run --defaults > /dev/null 2>&1 )
  out=$( EXTRA_ENV=( "${UNDO_ENV[@]}" ); run --doctor 2>&1 )
  check "doctor tells you a run can be undone" "$( print -r -- "${out}" | grep -c 'ok.*1 run.*can be undone' )" "1"
  use_plain_defaults
}

test_declaude () {
  local line out want
  line="$( grep -E "^    alias declaude=" "${ROOT}/ussuri.zsh" )"
  check "declaude is defined once, in the script" "$( grep -c -E "alias declaude=" "${ROOT}/ussuri.zsh" )" "1"
  out="$( printf '%s\n%s\n' "${line## }" "declaude" | zsh -f 2>/dev/null | od -An -c | tr -s ' ' )"
  want="$( printf '\033[?1000l\033[?1002l\033[?1003l\033[?1005l\033[?1006l\033[?1015l' | od -An -c | tr -s ' ' )"
  check "declaude turns off mouse reporting modes 1000 1002 1003 1005 1006 1015" "${out}" "${want}"
}

test_update_hint_off () {
  new_home; make_hint_remote 9.9.9
  : > "${LOG}"
  check "by default no hook, no check" "$( hint_state )" "hook=0"
  check "and no network" "$( calls 'curl -fsS -m' )" "0"
  check "and no files" "$( nfiles "${H}/.ussuri/update.*" )" "0"
  EXTRA_ENV=( UPDATE_HINT=true )
  run --version > /dev/null 2>&1; run -v --dryrun > /dev/null 2>&1
  EXTRA_ENV=()
  check "a manual run never checks, even when it is turned on" "$( calls 'curl -fsS -m' )" "0"
  rm -f "${STUBS}/curl"
}

test_update_hint_cycle () {
  new_home; make_hint_remote 9.9.9
  EXTRA_ENV=( UPDATE_HINT=true )
  : > "${LOG}"
  check "first login: nothing to say yet" "$( hint_state )" "hook=0"
  wait_for_latest
  check "but the check ran, in the background, and wrote what it found" "$( cat "${H}/.ussuri/update.latest" 2> /dev/null )" "9.9.9"
  check "after one request" "$( calls 'curl -fsS -m' )" "1"
  check "and left a stamp" "$( [[ -f "${H}/.ussuri/update.check" ]] && echo yes || echo no )" "yes"
  : > "${LOG}"
  check "next login: the newer version is known, so the hint is queued for the first prompt" "$( hint_state )" "hook=1"
  check "without asking again (the stamp is fresh)" "$( calls 'curl -fsS -m' )" "0"
  check "and the hint is marked as shown today" "$( [[ -f "${H}/.ussuri/update.hinted" ]] && echo yes || echo no )" "yes"
  check "so the login after that is quiet" "$( hint_state )" "hook=0"
  touch -t "$( date -v-2d +%Y%m%d%H%M 2> /dev/null || date -d '2 days ago' +%Y%m%d%H%M )" "${H}/.ussuri/update.hinted"
  check "a day later it is mentioned again" "$( hint_state )" "hook=1"
  touch -t "$( date -v-2d +%Y%m%d%H%M 2> /dev/null || date -d '2 days ago' +%Y%m%d%H%M )" "${H}/.ussuri/update.check"
  : > "${LOG}"; hint_state > /dev/null; sleep 1
  check "and a day later it checks again" "$( calls 'curl -fsS -m' )" "1"
  EXTRA_ENV=()
  rm -f "${STUBS}/curl"
}

test_update_hint_nothing_newer () {
  new_home; make_hint_remote "$( grep -m1 '^# Version:' "${SRC}" | awk '{print $3}' )"
  EXTRA_ENV=( UPDATE_HINT=true )
  hint_state > /dev/null; wait_for_latest
  check "when the remote is the same version there is nothing to say" "$( hint_state )" "hook=0"
  make_hint_remote 0.0.1
  touch -t "$( date -v-2d +%Y%m%d%H%M 2> /dev/null || date -d '2 days ago' +%Y%m%d%H%M )" "${H}/.ussuri/update.check"
  hint_state > /dev/null; sleep 1
  check "or older (a development copy is newer than the release)" "$( hint_state )" "hook=0"
  EXTRA_ENV=()
  rm -f "${STUBS}/curl"
}

test_update_hint_bad_answers () {
  new_home; make_hint_remote 9.9.9
  EXTRA_ENV=( UPDATE_HINT=true )
  hint_state > /dev/null; wait_for_latest
  make_hint_remote garbage
  touch -t "$( date -v-2d +%Y%m%d%H%M 2> /dev/null || date -d '2 days ago' +%Y%m%d%H%M )" "${H}/.ussuri/update.check"
  : > "${LOG}"; hint_state > /dev/null; sleep 1
  check "an answer that isn't a version leaves what was known alone" "$( cat "${H}/.ussuri/update.latest" )" "9.9.9"
  check "and it did ask" "$( calls 'curl -fsS -m' )" "1"
  print -r -- "not a version" > "${H}/.ussuri/update.latest"
  check "a damaged file is ignored, not trusted" "$( hint_state )" "hook=0"
  EXTRA_ENV=()
  rm -f "${STUBS}/curl"
}

test_update_hint_does_not_block () {
  zmodload zsh/datetime 2> /dev/null
  new_home; make_hint_remote 9.9.9
  # A first login applies all the defaults, which is slow and nothing to do with the hint: do that first,
  # so what is timed is a login that does only the hint's work
  hint_state > /dev/null
  EXTRA_ENV=( UPDATE_HINT=true CURL_DELAY=3 )
  local start="${EPOCHREALTIME}" took
  hint_state > /dev/null
  took=$(( EPOCHREALTIME - start ))
  check "a login does not wait for the check (the fetch takes 3s, the login under 1.5s)" "$( (( took < 1.5 )) && echo fast || echo "SLOW ${took}" )" "fast"
  check "and nothing is left holding the terminal's output open (the call returned while it was still running)" "$( [[ -f "${H}/.ussuri/update.latest" ]] && echo already-done || echo still-running )" "still-running"
  wait_for_latest; sleep 4
  check "it finishes on its own afterwards" "$( cat "${H}/.ussuri/update.latest" 2> /dev/null )" "9.9.9"
  EXTRA_ENV=()
  rm -f "${STUBS}/curl"
}

test_show_update_hint () {
  load_function show_update_hint
  UPDATE_HINT_TEXT="ussuri 9.9.9 is available (this is 1.0.0): run ussuri.zsh --update"
  precmd_functions=( other_hook show_update_hint last_hook )
  local out
  out=$( show_update_hint )
  check "the hint says what is available and what to do" "${out}" "ussuri 9.9.9 is available (this is 1.0.0): run ussuri.zsh --update"
  show_update_hint > /dev/null
  check "and it takes itself out of the prompt hooks, leaving the others" "${precmd_functions[*]}" "other_hook last_hook"
  unset UPDATE_HINT_TEXT; precmd_functions=()
}

test_doctor_update_hint () {
  healthy_home
  local out
  out=$( run --doctor 2>&1 )
  check "doctor says nothing when the hint is off" "$( print -r -- "${out}" | grep -c -i 'update' )" "0"
  EXTRA_ENV=( UPDATE_HINT=true )
  out=$( run --doctor 2>&1 )
  check "when it is on and has not checked yet, it says so" "$( print -r -- "${out}" | grep -c 'ok.*update hint is on.*not checked yet' )" "1"
  print -r -- "9.9.9" > "${H}/.ussuri/update.latest"
  out=$( run --doctor 2>&1 )
  check "and warns when a newer version is known" "$( print -r -- "${out}" | grep -c 'warn.*9.9.9 is available' )" "1"
  EXTRA_ENV=()
}

test_brew_trust () {
  new_home
  # Everything in the formula list is installed except psychic, which is from a tap
  sed 's#.*/##' "${ROOT}/files/packages/macos.brew" | grep -v -x 'psychic' > "${TMP}/installed.txt"
  : > "${LOG}"
  run -P > /dev/null 2>&1
  check "a formula from a tap is installed by its full name" "$( grep -c -x 'brew install kshitijl/tap/psychic' "${LOG}" )" "1"
  check "its tap is trusted first, so a brew that refuses untrusted taps will load it" "$( grep -E '^brew (trust|install kshitijl)' "${LOG}" | head -1 )" "brew trust kshitijl/tap"
  check "the tap is trusted once" "$( grep -c -x 'brew trust kshitijl/tap' "${LOG}" )" "1"
  # An older brew has no trust command, so nothing is trusted and the install is as before
  touch "${TMP}/no-trust"
  : > "${LOG}"
  run -P > /dev/null 2>&1
  check "a brew without trust is not asked to trust anything" "$( grep -c '^brew trust' "${LOG}" )" "0"
  check "and still installs the formula" "$( grep -c -x 'brew install kshitijl/tap/psychic' "${LOG}" )" "1"
  rm -f "${TMP}/no-trust"
}

test_casks_and_taps () {
  new_home
  local files="${H}/.ussuri/files/packages"
  printf '%s\n' "# my apps" "some-app" "another-app" > "${files}/local.cask"
  printf '%s\n' "someone/tools" "Other/Repo" > "${files}/local.tap"
  # Everything in the formula list and the font is installed, one of the casks is, and one tap is (in lower case, as brew shows them)
  { sed 's#.*/##' "${ROOT}/files/packages/macos.brew"; print -r -- "font-fira-code-nerd-font"; print -r -- "another-app"; } > "${TMP}/installed.txt"
  print -r -- "other/repo" > "${TMP}/taps.txt"
  cat "${TMP}/installed.txt" "${TMP}/shipped-casks.txt" > "${H}/.ussuri/brew.list"; cp "${TMP}/taps.txt" "${H}/.ussuri/brew.taps"
  : > "${LOG}"
  run -P > /dev/null 2>&1
  check "a cask that is missing is installed as a cask" "$( grep -c '^brew install --cask some-app$' "${LOG}" )" "1"
  check "one that is installed is not" "$( grep -c 'another-app' "${LOG}" )" "0"
  check "a tap that is missing is added" "$( grep -c '^brew tap someone/tools$' "${LOG}" )" "1"
  check "one that is there is not, whatever the case" "$( grep -c -i 'other/repo' "${LOG}" )" "0"
  check "and nothing is installed as a plain formula by mistake" "$( grep -c -E '^brew install [^-]' "${LOG}" )" "0"
  check "taps come first, so a formula from one can be found" "$( grep -n -E '^brew (tap someone|install --cask some)' "${LOG}" | head -1 | grep -c 'tap someone' )" "1"
  check "the lists with something missing are not stamped as done (the one with nothing missing is)" "$( ls "${H}"/.ussuri/macos.*.sum 2> /dev/null | sed 's#.*/##' | tr '\n' ' ' )" "macos.brew.sum "
  # Now everything is there: each list is stamped separately
  { cat "${TMP}/installed.txt"; print -r -- "some-app"; } > "${TMP}/installed2.txt"; cp "${TMP}/installed2.txt" "${TMP}/installed.txt"
  printf '%s\n' "other/repo" "someone/tools" > "${TMP}/taps.txt"
  cat "${TMP}/installed.txt" "${TMP}/shipped-casks.txt" > "${H}/.ussuri/brew.list"; cp "${TMP}/taps.txt" "${H}/.ussuri/brew.taps"
  rm -f "${H}"/.ussuri/macos.*.sum
  : > "${LOG}"
  run -P > /dev/null 2>&1
  check "once everything is there nothing is run" "$( grep -c -E '^brew (install|tap [a-z])' "${LOG}" )" "0"
  check "and the formulae, casks and taps each get their own stamp" "$( ls "${H}"/.ussuri/macos.*.sum 2> /dev/null | sed 's#.*/##' | tr '\n' ' ' )" "macos.brew.sum macos.cask.sum macos.tap.sum "
}

test_casks_and_taps_dryrun () {
  new_home
  local files="${H}/.ussuri/files/packages"
  printf '%s\n' "some-app" > "${files}/local.cask"; printf '%s\n' "someone/tools" > "${files}/local.tap"
  local out
  out=$( run -P --dryrun --verbose 2>&1 | grep -E 'Executing: +brew (tap [a-z]|install --cask)' | sed 's/.*Executing: *//' | tr '\n' ',' )
  check "a dry run shows the tap and the cask it would add" "${out}" "brew tap someone/tools,brew install --cask some-app,"
}

test_casks_and_taps_defaults () {
  local f
  check "files/packages/macos.tap ships with nothing to install (examples are comments)" "$( grep -c -v -E '^[[:space:]]*(#|$)' "${ROOT}/files/packages/macos.tap" )" "0"
  # The casks that were formulae in macos.brew (installed, so the list is no longer empty)
  check "files/packages/macos.cask ships with the casks that used to be in macos.brew" "$( grep -v -E '^[[:space:]]*(#|$)' "${ROOT}/files/packages/macos.cask" | tr '\n' ' ' )" "blackhole-2ch multipass utm xquartz "
  new_home
  rm -f "${H}/.ussuri/files/packages/macos.cask" "${H}/.ussuri/files/packages/macos.tap"
  : > "${LOG}"
  grep -v -E '^(ansible|autoconf)$' "${ROOT}/files/packages/macos.brew" | sed 's#.*/##' > "${TMP}/installed.txt"
  cat "${TMP}/installed.txt" "${TMP}/shipped-casks.txt" > "${H}/.ussuri/brew.list"
  local out
  out=$( run -P 2>&1 )
  check "an install from before these lists existed still works, and processes the formulae" "$( grep -c -E '^brew install (ansible|autoconf)$' "${LOG}" )" "2"
  check "without complaint" "$( print -r -- "${out}" | grep -c -i 'error\|no such' )" "0"
}

test_font_is_installed_as_a_cask () {
  new_home
  rm -f "${H}/.ussuri/brew.list"; : > "${TMP}/installed.txt"
  : > "${LOG}"
  run -f > /dev/null 2>&1
  check "the Nerd Font is installed as a cask (it is not a formula, so as a formula it fails)" "$( grep -c '^brew install --cask font-fira-code-nerd-font$' "${LOG}" )" "1"
  check "and not as a plain formula" "$( grep -c '^brew install font-fira-code-nerd-font$' "${LOG}" )" "0"
}

# Lists of the packages `brew install` would be asked for in a dry run, sorted, on one line

dryrun_brew_installs () {
  run -P --dryrun --verbose 2>&1 | grep -E 'Executing: +brew install' | sed 's/.*install //' | sort | tr '\n' ' '
}

# A home where only what the layers add is missing (everything in the shipped list is installed)

layered_home () {
  new_home
  # the shipped formulae and the font (a login also checks the font), so only what a test adds is missing
  { sed 's#.*/##' "${ROOT}/files/packages/macos.brew"; print -r -- "font-fira-code-nerd-font"; } > "${TMP}/installed.txt"
  cat "${TMP}/installed.txt" "${TMP}/shipped-casks.txt" > "${H}/.ussuri/brew.list"
  LF="${H}/.ussuri/files/packages"
  mkdir -p "${LF}/profiles/work" "${LF}/profiles/home" "${LF}/hosts/box" "${LF}/hosts/other"
}

test_profile_layers () {
  layered_home
  print -r -- "common-extra" > "${LF}/local.brew"
  print -r -- "work-extra"   > "${LF}/profiles/work/local.brew"
  print -r -- "home-extra"   > "${LF}/profiles/home/local.brew"
  print -r -- "box-extra"    > "${LF}/hosts/box/local.brew"
  print -r -- "other-extra"  > "${LF}/hosts/other/local.brew"
  EXTRA_ENV=( PROFILE=work MACHINE=box )
  check "the profile and the machine add to the common list" "$( dryrun_brew_installs )" "box-extra common-extra work-extra "
  EXTRA_ENV=( MACHINE=box )
  check "with no profile only the common and machine lists apply" "$( dryrun_brew_installs )" "box-extra common-extra "
  EXTRA_ENV=( PROFILE=home MACHINE=other )
  check "another profile and machine get theirs, not the first ones" "$( dryrun_brew_installs )" "common-extra home-extra other-extra "
  EXTRA_ENV=( PROFILE=work MACHINE=box )
  print -r -- "work-cask" > "${LF}/profiles/work/local.cask"
  check "casks are layered the same way" "$( run -P --dryrun --verbose 2>&1 | grep -c 'brew install --cask work-cask' )" "1"
  run -P --version > /dev/null 2>&1
  EXTRA_ENV=( PROFILE=work )
  check "-M sets the profile for one run" "$( EXTRA_ENV=( MACHINE=box ); run -M home -P --dryrun --verbose 2>&1 | grep -c 'install home-extra' )" "1"
  EXTRA_ENV=()
}

test_profile_exclusions () {
  layered_home
  grep -v -E '^(ansible|autoconf)$' "${ROOT}/files/packages/macos.brew" | sed 's#.*/##' > "${TMP}/installed.txt"
  cat "${TMP}/installed.txt" "${TMP}/shipped-casks.txt" > "${H}/.ussuri/brew.list"
  printf '%s\n' '!ansible' '!not-in-the-list' > "${LF}/profiles/work/local.brew"
  EXTRA_ENV=( MACHINE=box )
  check "without the profile both missing packages are installed" "$( dryrun_brew_installs )" "ansible autoconf "
  EXTRA_ENV=( PROFILE=work MACHINE=box )
  check "a !name line in a profile takes a package out of the list" "$( dryrun_brew_installs )" "autoconf "
  print -r -- "ansible" > "${LF}/hosts/box/local.brew"
  check "and a later layer (the machine) can put it back" "$( dryrun_brew_installs )" "ansible autoconf "
  # names are matched exactly, never as patterns
  print -r -- "g++" > "${LF}/local.brew"; printf '%s\n' '!g*' '!ansible' > "${LF}/profiles/work/local.brew"; : > "${LF}/hosts/box/local.brew"
  check "an exclusion is an exact name, not a pattern (!g* removes nothing)" "$( dryrun_brew_installs )" "autoconf g++ "
  EXTRA_ENV=()
}

test_profile_checksum () {
  layered_home
  print -r -- "work-extra" > "${LF}/profiles/work/local.brew"
  EXTRA_ENV=( MACHINE=box ); : > "${LOG}"
  run -P > /dev/null 2>&1
  check "no profile: the shipped list is complete, so it is stamped" "$( [[ -f "${H}/.ussuri/macos.brew.sum" ]] && echo stamped || echo none )" "stamped"
  : > "${LOG}"
  EXTRA_ENV=( MACHINE=box DO_PACKAGE_CHECK=true )
  run > /dev/null 2>&1
  check "a login with nothing changed installs nothing" "$( grep -c '^brew install' "${LOG}" )" "0"
  EXTRA_ENV=( MACHINE=box DO_PACKAGE_CHECK=true PROFILE=work ); : > "${LOG}"
  run > /dev/null 2>&1
  check "switching to a profile with more packages is noticed on a login, without -P" "$( grep -c '^brew install work-extra$' "${LOG}" )" "1"
  EXTRA_ENV=()
}

test_profile_zinit () {
  new_home
  print -r -- "zinit () { print -r -- \"zinit \$*\" >> ${LOG}; }" > "${H}/.zinit/zinit.zsh"
  local z="${H}/.ussuri/files/zinit"
  mkdir -p "${z}/profiles/work" "${z}/profiles/home" "${z}/hosts/box" "${z}/hosts/other"
  print -r -- "zinit light l/common"  > "${z}/local.zsh"
  print -r -- "zinit light p/work"    > "${z}/profiles/work/local.zsh"
  print -r -- "zinit light p/home"    > "${z}/profiles/home/local.zsh"
  print -r -- "zinit light h/box"     > "${z}/hosts/box/local.zsh"
  print -r -- "zinit light h/other"   > "${z}/hosts/other/local.zsh"
  : > "${LOG}"
  EXTRA_ENV=( PROFILE=work MACHINE=box )
  run --zinit > /dev/null 2>&1
  check "plugins load in layer order: shipped, common, profile, machine" "$( grep -o -E 'zsh-syntax-highlighting|l/common|p/work|h/box' "${LOG}" | tr '\n' ' ' )" "zsh-syntax-highlighting l/common p/work h/box "
  check "and nothing from another profile or machine" "$( grep -c -E 'p/home|h/other' "${LOG}" )" "0"
  EXTRA_ENV=()
}

test_profile_names () {
  layered_home
  mkdir -p "${LF}/etc"
  print -r -- "evil-pkg" > "${LF}/etc/local.brew"
  local out
  for name in '../etc' 'a/b' '.hidden'; do
    EXTRA_ENV=( PROFILE="${name}" MACHINE=box )
    out=$( run -P --dryrun --verbose 2>&1 )
    check "profile '${name}' is refused, with a warning" "$( print -r -- "${out}" | grep -c "Ignoring PROFILE='${name}'" )" "1"
    check "and its path is never read (evil-pkg is not offered)" "$( print -r -- "${out}" | grep -c 'evil-pkg' )" "0"
  done
  EXTRA_ENV=( MACHINE='../etc' PROFILE=work )
  out=$( run -P --dryrun --verbose 2>&1 )
  check "a machine name with .. is refused too" "$( print -r -- "${out}" | grep -c "Ignoring MACHINE='../etc'" )" "1"
  # With no machine name the machine layer must not become the whole hosts/ directory
  print -r -- "box-extra" > "${LF}/hosts/box/local.brew"
  check "and then no machine layer is used (not every machine's)" "$( print -r -- "${out}" | grep -c 'box-extra' )" "0"
  EXTRA_ENV=()
}

test_profile_dotfiles () {
  new_home; make_dotfiles
  EXTRA_ENV=( PROFILE=work DOTFILES_HOST=box )
  run -L > /dev/null 2>&1
  check "dotfiles follow PROFILE" "$( cat "${H}/.gitconfig" 2> /dev/null )" "work gitconfig"
  new_home; make_dotfiles
  EXTRA_ENV=( PROFILE=work MACHINE=box )
  run -L > /dev/null 2>&1
  check "and the machine name (MACHINE) picks the host layer" "$( cat "${H}/.hostonly" 2> /dev/null )" "only on box"
  new_home; make_dotfiles
  mkdir -p "${H}/.ussuri/dotfiles/profiles/home"; print -r -- "home gitconfig" > "${H}/.ussuri/dotfiles/profiles/home/.gitconfig"
  EXTRA_ENV=( PROFILE=work DOTFILES_PROFILE=home MACHINE=nowhere )
  run -L > /dev/null 2>&1
  check "DOTFILES_PROFILE still overrides PROFILE for dotfiles alone" "$( cat "${H}/.gitconfig" 2> /dev/null )" "home gitconfig"
  new_home; make_dotfiles
  EXTRA_ENV=( DOTFILES_HOST='../x' )
  run -L > /dev/null 2>&1
  check "an invalid host never turns the host layer into every host's files" "$( [[ -e "${H}/.hostonly" ]] && echo linked || echo absent )" "absent"
  EXTRA_ENV=()
}

test_profile_update_keeps_layers () {
  new_home; make_release 9.9.9; UPDATE_ENV=()
  local files="${H}/.ussuri/files"
  mkdir -p "${files}/packages/profiles/work" "${files}/zinit/hosts/box"
  print -r -- "mine" > "${files}/packages/profiles/work/local.brew"
  print -r -- "mine too" > "${files}/zinit/hosts/box/local.zsh"
  run_update > /dev/null
  check "an update leaves profile and machine files alone" "$( cat "${files}/packages/profiles/work/local.brew" "${files}/zinit/hosts/box/local.zsh" | tr '\n' ',' )" "mine,mine too,"
}

test_doctor_profile () {
  healthy_home
  local out machine
  machine=$( zsh -c 'print -r -- ${HOST%%.*}' )
  out=$( run --doctor 2>&1 )
  check "doctor shows the machine name, which defaults to the short hostname" "$( print -r -- "${out}" | grep -c "ok.*machine: ${machine}" )" "1"
  check "and no profile" "$( print -r -- "${out}" | grep -c 'ok.*profile: none' )" "1"
  mkdir -p "${H}/.ussuri/files/packages/profiles/work"
  printf '%s\n' "a" "b" > "${H}/.ussuri/files/packages/profiles/work/local.brew"
  EXTRA_ENV=( PROFILE=work )
  out=$( run --doctor 2>&1 )
  EXTRA_ENV=()
  check "doctor names the profile" "$( print -r -- "${out}" | grep -c 'ok.*profile: work' )" "1"
  check "and counts the lines of its package list" "$( print -r -- "${out}" | grep -c 'ok.*local package list.*profiles/work.*2 lines' )" "1"
}

# The text under a label in the drift report: the label's line is followed by one line of names

drift_names () {
  print -r -- "$1" | grep -A1 -F "$2" | tail -1 | sed 's/^ *//; s/ *$//'
}

test_package_drift_macos () {
  layered_home
  local files="${H}/.ussuri/files/packages" out rc
  # ansible and autoconf are not installed, and zzz-extra is installed (a leaf) but not in any list
  { grep -v -E '^(ansible|autoconf)$' "${ROOT}/files/packages/macos.brew"; print -r -- "font-fira-code-nerd-font"; print -r -- "zzz-extra"; } > "${TMP}/installed.txt"
  printf '%s\n' zzz-extra git > "${TMP}/leaves.txt"
  print -r -- "wanted-app" > "${files}/local.cask"; print -r -- "other-app" > "${TMP}/casks.txt"
  print -r -- "someone/tools" > "${files}/local.tap"; print -r -- "example/tap" > "${TMP}/taps.txt"
  : > "${LOG}"
  local before after
  before=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  out=$( run --drift packages 2>&1 ); rc=$?
  after=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  check "formulae in the list that are not installed" "$( drift_names "${out}" 'formulae not installed (2)' )" "ansible autoconf"
  check "formulae installed that are not in any list (leaves only, not dependencies)" "$( drift_names "${out}" 'formulae installed but not in your lists (1)' )" "zzz-extra"
  check "casks in a list that are not installed" "$( drift_names "${out}" 'casks not installed (1)' )" "wanted-app"
  check "casks installed that are not in a list" "$( drift_names "${out}" 'casks installed but not in your lists (1)' )" "other-app"
  check "taps in a list that are not added" "$( drift_names "${out}" 'taps not added (1)' )" "someone/tools"
  check "taps added that are not in a list" "$( drift_names "${out}" 'taps added but not in your lists (1)' )" "example/tap"
  check "something from the lists is missing, so there is drift" "${rc}" "1"
  check "the summary counts what -P would install, and says the rest is for information" "$( print -r -- "${out}" | grep -c -E '4 packages from your lists are not installed.*3 installed' )" "1"
  check "it changes nothing in the home directory" "${after}" "${before}"
  check "and installs and adds nothing" "$( grep -c -E '^brew (install|tap [a-z])' "${LOG}" )" "0"
  # Only extras: information, not drift
  { sed 's#.*/##' "${ROOT}/files/packages/macos.brew"; print -r -- "font-fira-code-nerd-font"; print -r -- "zzz-extra"; } > "${TMP}/installed.txt"
  print -r -- "wanted-app" >> "${TMP}/casks.txt"; print -r -- "someone/tools" >> "${TMP}/taps.txt"
  out=$( run --drift packages 2>&1 ); rc=$?
  check "with everything installed and only extras, there is no drift" "${rc}" "0"
  check "but the extras are still shown, to help keep the lists up to date" "$( print -r -- "${out}" | grep -c 'but not in your lists' )" "3"
  check "and it says everything in the lists is in place" "$( print -r -- "${out}" | grep -c -i 'everything in your lists is installed' )" "1"
}

test_package_drift_cask_in_formula_list () {
  layered_home
  # A cask named in the formula list (brew install falls back to the cask), installed as a cask: it is neither
  # a missing formula nor an extra cask. The font is in the cask list and installed, so it is not an extra either
  print -r -- "some-cask-app" >> "${H}/.ussuri/files/packages/macos.brew"
  print -r -- "font-fira-code-nerd-font" > "${H}/.ussuri/files/packages/local.cask"
  { sed 's#.*/##' "${ROOT}/files/packages/macos.brew"; print -r -- "font-fira-code-nerd-font"; print -r -- "some-cask-app"; } > "${TMP}/installed.txt"
  # as brew list --formula would not show it: only brew list (both) and brew list --cask do
  printf '%s\n' some-cask-app font-fira-code-nerd-font > "${TMP}/casks.txt"
  local out rc
  out=$( run --drift packages 2>&1 ); rc=$?
  check "a cask named in the formula list and installed is not reported missing" "$( print -r -- "${out}" | grep -c 'some-cask-app' )" "0"
  check "so there is nothing to report" "${rc}:$( print -r -- "${out}" | grep -c -i 'everything in your lists is installed' )" "0:1"
}

test_package_drift_layers () {
  layered_home
  grep -v -E '^(ansible|autoconf)$' "${ROOT}/files/packages/macos.brew" | sed 's#.*/##' > "${TMP}/installed.txt"; print -r -- "font-fira-code-nerd-font" >> "${TMP}/installed.txt"
  printf '%s\n' '!ansible' "work-only" > "${LF}/profiles/work/local.brew"
  local out
  EXTRA_ENV=( MACHINE=box )
  out=$( run --drift packages 2>&1 )
  check "without a profile both are missing" "$( drift_names "${out}" 'formulae not installed (2)' )" "ansible autoconf"
  EXTRA_ENV=( PROFILE=work MACHINE=box )
  out=$( run --drift packages 2>&1 )
  check "with the profile an excluded package is not missing, and one it adds is" "$( drift_names "${out}" 'formulae not installed (2)' )" "autoconf work-only"
  EXTRA_ENV=()
}

test_package_drift_switch () {
  layered_home
  local out rc
  out=$( run --drift packages 2>&1 ); rc=$?
  check "packages alone does not mention settings" "$( print -r -- "${out}" | grep -c -E 'settings differ|^Settings' )" "0"
  out=$( run --drift settings 2>&1 )
  check "settings alone does not mention packages" "$( print -r -- "${out}" | grep -c '^Packages' )" "0"
  out=$( run --drift 2>&1 ); rc=$?
  check "a bare --drift is both, each under a heading" "$( print -r -- "${out}" | grep -c -E '^(Settings|Packages \(brew\))$' )" "2"
  out=$( run --drift all 2>&1 )
  check "--drift all is the same" "$( print -r -- "${out}" | grep -c -E '^(Settings|Packages \(brew\))$' )" "2"
  check "-G is the short form, and a switch after it is still a switch" "$( run -G -v 2>&1 | grep -c -E '^(Settings|Packages)' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  out=$( run --drift nonsense 2>&1 ); rc=$?
  check "anything else is an error that says what is allowed" "${rc}:$( print -r -- "${out}" | grep -c 'settings, packages or all' )" "2:1"
}

test_package_drift_linux () {
  make_linux_stubs
  local row manager osid list lines out rc
  # Everything the apt list names, as dpkg would show it, to test the no-drift case
  for row in 'apt ubuntu ubuntu.apt' 'pacman arch arch.pacman' 'dnf fedora fedora.dnf' 'apk alpine alpine.apk'; do
    set -- ${=row}; manager="$1"; osid="$2"; list="$3"
    new_home
    print -r -- "ID=${osid}" > "${TMP}/os-release"
    printf '%s\n' git my-manual-pkg > "${TMP}/manual.txt"
    printf '%s\n' git curl "my-manual-pkg=1.2" > "${TMP}/apk-world"
    lines=$( grep -c -v -E '^[[:space:]]*(#|$)' "${ROOT}/files/packages/${list}" )
    EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" APK_WORLD_FILE="${TMP}/apk-world" ); : > "${LOG}"
    out=$( run --drift packages 2>&1 ); rc=$?
    EXTRA_ENV=()
    check "${manager}: the heading names the package manager" "$( print -r -- "${out}" | grep -c "^Packages (${manager})$" )" "1"
    check "${manager}: everything in the list but git (the only one installed) is missing" "$( print -r -- "${out}" | grep -c "not installed ($(( lines - 1 )))" )" "1"
    check "${manager}: an explicitly installed package that is not listed is shown" "$( print -r -- "${out}" | grep -c 'my-manual-pkg' )" "1"
    check "${manager}: there is drift" "${rc}" "1"
    check "${manager}: nothing is installed or run with sudo" "$( grep -c -E '^sudo|^(apt|dnf|pacman|apk) (install|add|-S)' "${LOG}" )" "0"
  done
  # Nothing missing: everything the list names is installed
  new_home; print -r -- "ID=ubuntu" > "${TMP}/os-release"; : > "${TMP}/manual.txt"
  stub dpkg "echo \"dpkg \$*\" >> ${LOG}; sed -e '/^[[:space:]]*#/d;/^[[:space:]]*\$/d;s/^/ii  /;s/\$/  1.0 all x/' ${ROOT}/files/packages/ubuntu.apt"
  EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" )
  out=$( run --drift packages 2>&1 ); rc=$?
  EXTRA_ENV=()
  check "with everything installed there is no drift" "${rc}:$( print -r -- "${out}" | grep -c -i 'everything in your lists is installed' )" "0:1"
}

test_package_drift_unavailable () {
  make_linux_stubs
  new_home; print -r -- "ID=opensuse-leap" > "${TMP}/os-release"
  local out rc
  EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" )
  out=$( run --drift packages 2>&1 ); rc=$?
  check "on a distribution with no supported package manager it says so, and is not drift" "${rc}:$( print -r -- "${out}" | grep -c -i "isn't available" )" "2:1"
  print -r -- "ID=ubuntu" > "${TMP}/os-release"; rm -f "${STUBS}/apt-get"
  out=$( run --drift packages 2>&1 ); rc=$?
  # The stub is removed, but a host that has the real apt-get (Debian and Ubuntu) still finds it
  if [[ -x /usr/bin/apt-get || -x /bin/apt-get ]]; then
    print "  skip  the package manager's own tool is not installed (this host has apt-get)"
  else
    check "when the package manager's own tool is not installed it says which" "${rc}:$( print -r -- "${out}" | grep -c 'apt-get' )" "2:1"
  fi
  EXTRA_ENV=()
}

# Run tests/package-names.zsh in the sandbox, with the given extra environment

run_names () {
  env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:/usr/bin:/bin:/usr/sbin:/sbin" "${TEST_OS_ENV[@]}" "$@" \
    zsh "${ROOT}/tests/package-names.zsh" 2>&1
}

test_package_names () {
  make_linux_stubs
  new_home
  local list="${ROOT}/files/packages/ubuntu.apt" out rc
  grep -v -E '^[[:space:]]*(#|$)' "${list}" > "${TMP}/known.txt"
  # apt-cache show NAME succeeds for the names in known.txt
  stub apt-cache "grep -q -x -F \"\$2\" ${TMP}/known.txt"
  print -r -- "ID=ubuntu" > "${TMP}/os-release"
  out=$( run_names USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); rc=$?
  check "when every name is found it says so and succeeds" "${rc}:$( print -r -- "${out}" | grep -c 'all found' )" "0:1"
  check "and it names the list and the package manager it checked with" "$( print -r -- "${out}" | grep -c '^ubuntu.apt (apt)$' )" "1"
  grep -v -x 'ansible' "${TMP}/known.txt" > "${TMP}/known2.txt"; mv "${TMP}/known2.txt" "${TMP}/known.txt"
  out=$( run_names USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); rc=$?
  check "a name that is not in the repositories is reported, and fails" "${rc}:$( print -r -- "${out}" | grep -c 'NOT FOUND ansible$' )" "1:1"
  check "with a count" "$( print -r -- "${out}" | grep -c -E '[0-9]+ names checked, 1 not found' )" "1"
  rm -f "${STUBS}/apt-get"
  out=$( run_names USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); rc=$?
  if [[ -x /usr/bin/apt-get || -x /bin/apt-get ]]; then
    print "  skip  without the package manager's own tool (this host has apt-get)"
  else
    check "without the package manager's own tool there is nothing to check with (status 2)" "${rc}:$( print -r -- "${out}" | grep -c 'apt-get is not installed' )" "2:1"
  fi
  print -r -- "ID=opensuse-leap" > "${TMP}/os-release"
  out=$( run_names USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); rc=$?
  check "and none on a distribution with no supported manager (status 2)" "${rc}:$( print -r -- "${out}" | grep -c 'No supported package manager' )" "2:1"
}

test_package_names_lists () {
  # Each list is checked with its own manager's lookup: a name present only for the right one is found
  make_linux_stubs
  new_home
  local row manager osid list out rc
  for row in 'pacman arch arch.pacman' 'dnf fedora fedora.dnf' 'apk alpine alpine.apk'; do
    set -- ${=row}; manager="$1"; osid="$2"; list="$3"
    print -r -- "ID=${osid}" > "${TMP}/os-release"
    grep -v -E '^[[:space:]]*(#|$)' "${ROOT}/files/packages/${list}" > "${TMP}/known.txt"
    case "${manager}" in
      pacman) stub pacman "[ \"\$1\" = -Si ] && grep -q -x -F \"\$2\" ${TMP}/known.txt" ;;
      dnf)    stub dnf "[ \"\$2\" = repoquery ] && grep -x -F \"\$3\" ${TMP}/known.txt; exit 0" ;;
      apk)    stub apk "[ \"\$1\" = search ] && grep -x -F \"\$3\" ${TMP}/known.txt | sed 's/\$/-1.0-r0/'; exit 0" ;;
    esac
    out=$( run_names USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); rc=$?
    check "${manager}: every name in ${list} is found by ${manager}'s own lookup" "${rc}:$( print -r -- "${out}" | grep -c 'all found' )" "0:1"
    grep -v -x 'git' "${TMP}/known.txt" > "${TMP}/known2.txt"; mv "${TMP}/known2.txt" "${TMP}/known.txt"
    out=$( run_names USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); rc=$?
    check "${manager}: and one that is not there is reported" "${rc}:$( print -r -- "${out}" | grep -c 'NOT FOUND git$' )" "1:1"
  done
}

test_package_names_brew () {
  new_home
  # A formula, a cask named in the formula list (found through brew's cask fallback), and a name that exists nowhere
  printf '%s\n' a-formula a-cask-in-the-formula-list nowhere-at-all > "${TMP}/formula-names.txt"
  stub brew "case \"\$2\" in --formula) grep -q -x -F \"\$4\" ${TMP}/known-formulae.txt;; --cask) grep -q -x -F \"\$4\" ${TMP}/known-casks.txt;; esac"
  grep -v -E '^[[:space:]]*(#|$)' "${ROOT}/files/packages/macos.brew" > "${TMP}/known-formulae.txt"
  grep -v -E '^[[:space:]]*(#|$)' "${ROOT}/files/packages/macos.cask" > "${TMP}/known-casks.txt"
  local out rc
  out=$( run_names USSURI_OS=darwin ); rc=$?
  check "the Homebrew lists are checked too (formulae, then casks)" "${rc}:$( print -r -- "${out}" | grep -c -E '^macos\.(brew|cask) \(brew' )" "0:2"
  grep -v -x 'xquartz' "${TMP}/known-casks.txt" > "${TMP}/kc2.txt"; mv "${TMP}/kc2.txt" "${TMP}/known-casks.txt"
  out=$( run_names USSURI_OS=darwin ); rc=$?
  check "a cask that is not known is reported" "${rc}:$( print -r -- "${out}" | grep -c 'NOT FOUND xquartz$' )" "1:1"
  # The shipped lists have no cask named in the formula list any more, so the fallback brew install makes from a formula
  # name to a cask is not exercised here: checking a cask name is only done against the cask list
  print -r -- "xquartz" >> "${TMP}/known-casks.txt"
  out=$( run_names USSURI_OS=darwin ); rc=$?
  check "and with it known, the lists are all found" "${rc}:$( print -r -- "${out}" | grep -c 'all found' )" "0:1"
  make_stubs
}

test_two_line_prompt () {
  new_home
  check "by default the top line is user@host, the OS version and the architecture, above the line you have" "$( layout_state )" 'left=context os_version cpu_arch newline os_icon dir vcs | right=date newline status time | context=${P9K_CONTENT}'
  check "and p10k is told to reload, once" "$( grep -c '^p10k reload$' "${LOG}" )" "1"
  EXTRA_ENV=( PROMPT_TWO_LINE=false )
  check "PROMPT_TWO_LINE=false leaves the layout alone" "$( layout_state )" "left=os_icon dir vcs | right=status time context | context=hidden"
  EXTRA_ENV=( PROMPT_TOP_ELEMENTS="os_icon context" )
  check "any segments can be on the top line, and move up from the bottom one" "$( layout_state )" 'left=os_icon context newline dir vcs | right=date newline status time | context=${P9K_CONTENT}'
  EXTRA_ENV=( PROMPT_TOP_ELEMENTS="os_icon" PROMPT_TOP_RIGHT_ELEMENTS="time" )
  check "the top line can have right hand segments too, and context stays hidden if it is not up there" "$( layout_state )" "left=os_icon newline dir vcs | right=time newline status context | context=hidden"
  EXTRA_ENV=( PROMPT_TOP_ELEMENTS="context" PROMPT_TOP_RIGHT_ELEMENTS="status time" )
  check "a segment is on the top line only, never repeated at the bottom" "$( layout_state | grep -o 'right=.*|' )" 'right=status time newline |'
  local cwd="${TMP}/cwd" out
  mkdir -p "${cwd}"
  EXTRA_ENV=( PROMPT_TOP_ELEMENTS='context $(touch EVIL) dir' )
  out=$( cd "${cwd}" && layout_state )
  check "a name that is not a plain segment name is ignored, and the others are used" "${out}" 'left=context dir newline os_icon vcs | right=date newline status time | context=${P9K_CONTENT}'
  check "and nothing in it is executed" "$( [[ -e "${cwd}/EVIL" ]] && echo executed || echo safe )" "safe"
  check "with a warning that says which" "$( cd "${cwd}" && env -i HOME="${H}" USER=tester PATH="${STUBS}:/usr/bin:/bin" "${TEST_OS_ENV[@]}" PROMPT_TOP_ELEMENTS='a;b' zsh -c 'src="$1"; shift; source "${src}" 2>&1' zsh "${SCRIPT}" | grep -c "Ignoring 'a;b'" )" "1"
  EXTRA_ENV=()
}

test_two_line_prompt_leaves_other_setups_alone () {
  new_home
  # A p10k config that already has two lines is the user's own: it is not given a third
  cat > "${H}/.p10k.zsh" << 'EOF'
typeset -g POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=( dir newline prompt_char )
typeset -g POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=( status )
EOF
  local out
  out=$( env -i HOME="${H}" USER=tester PATH="${STUBS}:/usr/bin:/bin" "${TEST_OS_ENV[@]}" zsh -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "left=${POWERLEVEL9K_LEFT_PROMPT_ELEMENTS[*]}"' zsh "${SCRIPT}" )
  check "a config that is already more than one line is left alone" "${out}" "left=dir newline prompt_char"
  # Another prompt engine: no p10k config is read at all, so nothing is laid out
  EXTRA_ENV=( PROMPT_ENGINE=posh )
  check "with oh-my-posh as the engine there is no p10k layout" "$( layout_state )" "left= | right= | context=hidden"
  EXTRA_ENV=( PROMPT_ENGINE=none )
  check "or with no prompt engine" "$( layout_state )" "left= | right= | context=hidden"
  EXTRA_ENV=()
}

test_two_line_prompt_dryrun () {
  new_home
  cat > "${H}/.p10k.zsh" << 'EOF'
typeset -g POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=( os_icon dir vcs )
EOF
  local out
  out=$( env -i HOME="${H}" USER=tester PATH="${STUBS}:/usr/bin:/bin" "${TEST_OS_ENV[@]}" zsh "${SCRIPT}" -T --dryrun --verbose 2>&1 )
  check "--dryrun shows the layout step without doing it" "$( print -r -- "${out}" | grep -c 'Executing: *apply_prompt_top_line' )" "1"
}

test_apply_prompt_top_line_unit () {
  load_function apply_prompt_top_line
  load_function prompt_engine_is
  local reloads=0
  p10k () { reloads=$(( reloads + 1 )) }
  PROMPT_ENGINE=p10k PROMPT_TWO_LINE=true PROMPT_TOP_ELEMENTS="context" PROMPT_TOP_RIGHT_ELEMENTS=""
  POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=( os_icon dir vcs )
  POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=( status time )
  apply_prompt_top_line
  check "the left list gets the top elements, a newline, then what was there" "${POWERLEVEL9K_LEFT_PROMPT_ELEMENTS[*]}" "context newline os_icon dir vcs"
  apply_prompt_top_line
  check "running it again changes nothing (the layout is already more than one line)" "${POWERLEVEL9K_LEFT_PROMPT_ELEMENTS[*]}:${reloads}" "context newline os_icon dir vcs:1"
  # a p10k that is not loaded yet: the variables are set and nothing is reloaded
  unfunction p10k
  POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=( dir ); POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=( status )
  apply_prompt_top_line 2> /dev/null
  check "without p10k loaded yet it still sets the layout, for p10k to read when it loads" "${POWERLEVEL9K_LEFT_PROMPT_ELEMENTS[*]}" "context newline dir"
  unset POWERLEVEL9K_LEFT_PROMPT_ELEMENTS POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS PROMPT_ENGINE PROMPT_TWO_LINE PROMPT_TOP_ELEMENTS PROMPT_TOP_RIGHT_ELEMENTS
}

test_macos_version_segment () {
  load_function apply_prompt_top_line
  load_function define_os_version_segments
  load_function prompt_engine_is
  local plist="${TMPDIR:-/tmp}/SystemVersion.$$.plist" shown=""
  printf '<dict>\n\t<key>ProductName</key>\n\t<string>macOS</string>\n\t<key>ProductVersion</key>\n\t<string>15.1</string>\n</dict>\n' > "${plist}"
  p10k () { [[ "$1" == segment ]] && shown="${*[2,-1]}" }
  PROMPT_ENGINE=p10k PROMPT_TWO_LINE=true PROMPT_TOP_ELEMENTS="context macos_version" PROMPT_TOP_RIGHT_ELEMENTS="" MACOS_VERSION_FILE="${plist}"
  POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=( os_icon dir ); POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=( time )
  apply_prompt_top_line
  check "macos_version goes on the top line like any segment" "${POWERLEVEL9K_LEFT_PROMPT_ELEMENTS[*]}" "context macos_version newline os_icon dir"
  prompt_macos_version
  check "it shows the product name and version from the system file" "${shown}" "-f 250 -t macOS 15.1"
  shown=""; MACOS_VERSION_FILE="${plist}.missing"
  define_os_version_segments
  prompt_macos_version
  check "and nothing where there is no such file (not a Mac)" "${shown}" ""
  printf 'NAME="Ubuntu"\nVERSION_ID="24.04"\nPRETTY_NAME="Ubuntu 24.04 LTS"\n' > "${plist}.os"
  OS_RELEASE_FILE="${plist}.os"; MACOS_VERSION_FILE="${plist}"
  define_os_version_segments
  shown=""; prompt_os_version
  check "os_version is the Mac's version on a Mac" "${shown}" "-f 250 -t macOS 15.1"
  MACOS_VERSION_FILE="${plist}.missing"
  define_os_version_segments
  shown=""; prompt_os_version
  check "and the distribution's name on Linux" "${shown}" "-f 250 -t Ubuntu 24.04 LTS"
  shown=""; prompt_linux_version
  check "linux_version shows the same" "${shown}" "-f 250 -t Ubuntu 24.04 LTS"
  shown=""; prompt_macos_version
  check "and macos_version nothing there" "${shown}" ""
  printf 'NAME="Alpine Linux"\nVERSION_ID=3.20.1\n' > "${plist}.os"
  define_os_version_segments
  check "without PRETTY_NAME it is the name and version" "${OS_VERSION_TEXT}" "Alpine Linux 3.20.1"
  rm -f "${plist}" "${plist}.os"
  unfunction p10k prompt_macos_version prompt_linux_version prompt_os_version
  unset POWERLEVEL9K_LEFT_PROMPT_ELEMENTS POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS PROMPT_ENGINE PROMPT_TWO_LINE PROMPT_TOP_ELEMENTS PROMPT_TOP_RIGHT_ELEMENTS MACOS_VERSION_FILE MACOS_VERSION_TEXT LINUX_VERSION_TEXT OS_VERSION_TEXT OS_RELEASE_FILE
}

test_top_line_date () {
  load_function apply_prompt_top_line
  load_function prompt_engine_is
  p10k () { : }
  PROMPT_ENGINE=p10k PROMPT_TWO_LINE=true PROMPT_TOP_ELEMENTS="context" PROMPT_TOP_RIGHT_ELEMENTS="date"
  POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=( dir ); POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=( time )
  unset POWERLEVEL9K_DATE_FORMAT POWERLEVEL9K_DATE_FOREGROUND
  apply_prompt_top_line
  check "date goes on the right of the top line" "${POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS[*]}" "date newline time"
  check "and shows the day and date" "${POWERLEVEL9K_DATE_FORMAT}" '%D{%a %d %b %Y}'
  check "in a light grey that can be read on the prompt's background" "${POWERLEVEL9K_DATE_FOREGROUND}" "250"
  POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=( dir ); POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=( time )
  POWERLEVEL9K_DATE_FORMAT='%D{%d/%m}'
  apply_prompt_top_line
  POWERLEVEL9K_DATE_FOREGROUND=33
  check "a format the config chose is kept" "${POWERLEVEL9K_DATE_FORMAT}" '%D{%d/%m}'
  apply_prompt_top_line
  check "and so is a colour" "${POWERLEVEL9K_DATE_FOREGROUND}" "33"
  POWERLEVEL9K_LEFT_PROMPT_ELEMENTS=( dir ); POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS=( time )
  PROMPT_TOP_RIGHT_ELEMENTS="none"
  apply_prompt_top_line
  check "none means nothing on the right (and is not taken for a segment)" "${POWERLEVEL9K_LEFT_PROMPT_ELEMENTS[*]}|${POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS[*]}" "context newline dir|newline time"
  unfunction p10k
  unset POWERLEVEL9K_LEFT_PROMPT_ELEMENTS POWERLEVEL9K_RIGHT_PROMPT_ELEMENTS POWERLEVEL9K_DATE_FORMAT POWERLEVEL9K_DATE_FOREGROUND PROMPT_ENGINE PROMPT_TWO_LINE PROMPT_TOP_ELEMENTS PROMPT_TOP_RIGHT_ELEMENTS
}

test_color_contrast () {
  load_function color_rgb
  load_function color_contrast
  color_contrast 238 238;     check "the same colour is 1 to 1" "${COLOR_CONTRAST}" "1.0"
  color_contrast 15 0;        check "white on black is 21 to 1" "${COLOR_CONTRAST}" "21.0"
  color_contrast 0 15;        check "whichever way round" "${COLOR_CONTRAST}" "21.0"
  color_contrast '#ffffff' '#000000'; check "a hex colour works" "${COLOR_CONTRAST}" "21.0"
  color_contrast white black; check "and a name" "${COLOR_CONTRAST}" "$( color_contrast 7 0; print -r -- "${COLOR_CONTRAST}" )"
  color_contrast 250 238;     check "the light grey on the prompt's background is readable" "$( (( COLOR_CONTRAST >= 3 )) && print readable )" "readable"
  color_contrast 66 238;      check "p10k's time colour is not" "$( (( COLOR_CONTRAST < 3 )) && print hard )" "hard"
  color_contrast 300 238;     check "a number out of range is no colour" "${COLOR_CONTRAST:-none}" "none"
  color_contrast banana 238;  check "nor is a word" "${COLOR_CONTRAST:-none}" "none"
  color_rgb 196;              check "the colour cube" "${COLOR_RGB[*]}" "255 0 0"
  color_rgb 244;              check "the grey ramp" "${COLOR_RGB[*]}" "128 128 128"
}

test_command_not_found_args () {
  # Homebrew's handler is stood in for here, so this does not depend on Homebrew being on the host. It is called with "$*",
  # so `ncdu --version` must reach it as "ncdu", not as the whole line
  local out
  out=$( load_function ussuri_command_not_found; homebrew_command_not_found_handle () { print -r -- "hint for $1" }; ussuri_command_not_found; command_not_found_handler ncdu --version )
  check "the handler gets the command name when there are arguments" "${out}" "hint for ncdu"
  out=$( load_function ussuri_command_not_found; homebrew_command_not_found_handle () { print -r -- "hint for $1" }; ussuri_command_not_found; command_not_found_handler ncdu )
  check "and the same without them" "${out}" "hint for ncdu"
  out=$( load_function ussuri_command_not_found; ussuri_command_not_found; print -r -- "defined:${+functions[command_not_found_handler]}" )
  check "without Homebrew's handler, nothing is defined (other platforms keep theirs)" "${out}" "defined:0"
}

test_prompt_preview_cpu_arch () {
  new_home
  local out expected
  out=$( run --prompt-preview 2>&1 )
  # powerlevel10k's cpu_arch: /proc/sys/kernel/arch, else machine, else arch
  if [[ -r /proc/sys/kernel/arch ]]; then
    expected="$(</proc/sys/kernel/arch)"
  else
    expected="$( command -v machine > /dev/null && command machine 2> /dev/null || command arch 2> /dev/null )"
  fi
  check "the preview shows the architecture the way the prompt does" "$( print -r -- "${out}" | grep -c -E "^  left +cpu_arch +${expected} " )" "1"
}

test_prompt_preview () {
  new_home
  local out before after
  out=$( run --prompt-preview 2>&1 )
  check "it lists the top line segments with their text" "$( print -r -- "${out}" | grep -c -E 'left +context +tester@.* ok$' )" "1"
  check "the OS version and the architecture" "$( print -r -- "${out}" | grep -c -E '^  left +(os_version|cpu_arch) ' )" "2"
  check "the date, with the day" "$( print -r -- "${out}" | grep -c -E 'right +date +[A-Z][a-z]{2} [0-9]{2} [A-Z][a-z]{2} [0-9]{4} ' )" "1"
  check "with the colours, and the background" "$( print -r -- "${out}" | grep -c -E 'fg 250 +on 238 +contrast 5.1' )" "2"
  check "the bottom line is listed by name, from your config" "$( print -r -- "${out}" | grep -c -E '^Bottom line .*os_icon dir vcs' )" "1"
  check "no escape codes when it is not a terminal" "$( print -r -- "${out}" | grep -c $'\e' )" "0"
  if command -v python3 > /dev/null 2>&1; then
    out=$( run_on_tty n --prompt-preview 2>&1 )
    check "on a terminal each line is drawn in its colours (real escape codes)" "$( print -r -- "${out}" | grep -c $'\e\\[38;5;180m\e\\[48;5;238m' )" "1"
    check "and none is a literal backslash e" "$( print -r -- "${out}" | grep -c '\\e\[' )" "0"
  fi
  before=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  run --prompt-preview > /dev/null 2>&1
  after=$( cd "${H}" && find . | sort | md5 2> /dev/null || find . | sort | md5sum )
  check "it changes nothing" "${after}" "${before}"
  EXTRA_ENV=( PROMPT_TOP_RIGHT_ELEMENTS="time" )
  out=$( run --prompt-preview 2>&1 )
  check "a colour that is hard to read is marked" "$( print -r -- "${out}" | grep -c -E 'right +time .*contrast 2\.[0-9] +low' )" "1"
  EXTRA_ENV=( PROMPT_ENGINE=none )
  out=$( run --prompt-preview 2>&1 )
  check "with no p10k there is nothing to preview, and it says so" "$( print -r -- "${out}" | grep -c 'no powerlevel10k layout' )" "1"
  EXTRA_ENV=( PROMPT_TWO_LINE=false )
  out=$( run --prompt-preview 2>&1 )
  check "a one line prompt has no top line" "$( print -r -- "${out}" | grep -c 'the prompt has no top line' )" "1"
  EXTRA_ENV=()
  # a p10k that does not have a segment of that name
  mkdir -p "${H}/.powerlevel10k/internal"
  printf '\nprompt_context() {\n}\nprompt_date() {\n}\nfunction prompt_time() {\n}\n' > "${H}/.powerlevel10k/internal/p10k.zsh"
  EXTRA_ENV=( PROMPT_TOP_ELEMENTS="context cpu_arch" )
  out=$( run --prompt-preview 2>&1 )
  check "a name p10k has no segment for is marked unknown" "$( print -r -- "${out}" | grep -c -E 'cpu_arch .*unknown$' )" "1"
  check "and the ones it has are not" "$( print -r -- "${out}" | grep -c -E 'context .* ok$' )" "1"
  EXTRA_ENV=()
}

test_doctor_prompt_segments () {
  healthy_home
  local out
  out=$( run --doctor 2>&1 )
  check "doctor is happy with the default top line" "$( print -r -- "${out}" | grep -c 'ok.*top line segments exist and are readable' )" "1"
  EXTRA_ENV=( PROMPT_TOP_RIGHT_ELEMENTS="time" )
  out=$( run --doctor 2>&1 )
  check "and warns about a colour that can't be read, and what to set" "$( print -r -- "${out}" | grep -c "warn.*'time' is hard to read.*POWERLEVEL9K_TIME_FOREGROUND" )" "1"
  EXTRA_ENV=( PROMPT_TOP_ELEMENTS='context a;b' )
  out=$( run --doctor 2>&1 )
  check "and about a word that is not a segment name" "$( print -r -- "${out}" | grep -c "warn.*'a;b'.*not a segment name" )" "1"
  mkdir -p "${H}/.powerlevel10k/internal"
  printf '\nprompt_context() {\n}\nprompt_date() {\n}\n' > "${H}/.powerlevel10k/internal/p10k.zsh"
  EXTRA_ENV=( PROMPT_TOP_ELEMENTS="context cpu_arch" )
  out=$( run --doctor 2>&1 )
  check "and about a segment this p10k does not have" "$( print -r -- "${out}" | grep -c "warn.*'cpu_arch' is not one this powerlevel10k has" )" "1"
  EXTRA_ENV=( PROMPT_TWO_LINE=false )
  out=$( run --doctor 2>&1 )
  check "with a one line prompt there is nothing to check" "$( print -r -- "${out}" | grep -c 'top line segment' )" "0"
  EXTRA_ENV=()
}

test_top_line_per_machine () {
  new_home
  local u="${H}/.ussuri" out
  mkdir -p "${u}/hosts/laptop" "${u}/profiles/work"
  print -r -- "PROMPT_TOP_RIGHT_ELEMENTS='battery date'" > "${u}/hosts/laptop/local.config"
  print -r -- "PROMPT_TOP_ELEMENTS='context kubecontext'" > "${u}/profiles/work/local.config"
  out=$( run --prompt-preview 2>&1 )
  check "by default every machine has the same top line" "$( print -r -- "${out}" | grep -c -E '^  right +battery' ):$( print -r -- "${out}" | grep -c -E '^  left +kubecontext' )" "0:0"
  EXTRA_ENV=( MACHINE=laptop )
  out=$( run --prompt-preview 2>&1 )
  check "a host's local.config adds a segment for that machine" "$( print -r -- "${out}" | grep -c -E '^  right +battery' )" "1"
  check "and the others stay as they were" "$( print -r -- "${out}" | grep -c -E '^  left +(context|os_version|cpu_arch) ' )" "3"
  EXTRA_ENV=( PROFILE=work )
  out=$( run --prompt-preview 2>&1 )
  check "a profile's local.config changes the left of the top line" "$( print -r -- "${out}" | grep -c -E '^  left +kubecontext' ):$( print -r -- "${out}" | grep -c -E '^  left +os_version ' )" "1:0"
  out=$( run --set PROMPT_TOP_RIGHT_ELEMENTS "aws date" -H laptop 2>&1 )
  check "--set -H writes it there" "$( grep -c "^PROMPT_TOP_RIGHT_ELEMENTS=" "${u}/hosts/laptop/local.config" ):$( grep "^PROMPT_TOP_RIGHT_ELEMENTS=" "${u}/hosts/laptop/local.config" )" "1:PROMPT_TOP_RIGHT_ELEMENTS='aws date'"
  EXTRA_ENV=()
}

test_doctor_prompt_layout () {
  healthy_home
  local out
  out=$( run --doctor 2>&1 )
  check "doctor says the prompt is two lines, and what is on the top one" "$( print -r -- "${out}" | grep -c 'ok.*two line prompt.*top line: context' )" "1"
  EXTRA_ENV=( PROMPT_TWO_LINE=false )
  out=$( run --doctor 2>&1 )
  check "or that it is one" "$( print -r -- "${out}" | grep -c 'ok.*single line prompt' )" "1"
  EXTRA_ENV=()
}

# Source the script as a login shell and report what atuin's init left behind

atuin_state () {
  env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:/usr/bin:/bin:/usr/sbin:/sbin" "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" \
    zsh -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1; print -r -- "flags=[${ATUIN_INIT_FLAGS:-none}]"' zsh "${SCRIPT}"
}

test_cargo_crates () {
  new_home
  local stamp="${H}/.ussuri/cargo.crates.sum"
  check "xcp is in cargo.crates (not in any OS package list)" "$( grep -c -x 'xcp' "${ROOT}/files/packages/cargo.crates" )" "1"
  check "xcp is in no OS package list" "$( local f n=0; for f in "${ROOT}"/files/packages/*.{apt,pacman,dnf,apk,nix,brew}(N); do grep -q -x 'xcp' "${f}" && n=$(( n + 1 )); done; print -r -- "${n}" )" "0"
  # No cargo yet: nothing is run, and nothing is stamped, so the next login tries again
  run -P > /dev/null 2>&1
  check "without cargo, a login runs no cargo command" "$( calls 'cargo' )" "0"
  check "and leaves no stamp, so it is tried again once cargo is there" "$( [[ -f "${stamp}" ]] && echo yes || echo no )" "no"
  # cargo appears (as rustup would leave it): xcp is installed into CARGO_HOME/bin and stamped
  cat > "${STUBS}/cargo" << EOF
#!/bin/sh
echo "cargo \$*" >> ${LOG}
if [ "\$1" = install ]; then
  mkdir -p ${H}/.cargo/bin
  printf '#!/bin/sh\nexit 0\n' > ${H}/.cargo/bin/\$3
  chmod +x ${H}/.cargo/bin/\$3
fi
exit 0
EOF
  chmod +x "${STUBS}/cargo"
  run -P > /dev/null 2>&1
  check "with cargo, xcp is installed with --locked" "$( calls 'cargo install --locked xcp' )" "1"
  check "and the binary is in ~/.cargo/bin" "$( [[ -x "${H}/.cargo/bin/xcp" ]] && echo yes || echo no )" "yes"
  check "and the list is stamped" "$( [[ -f "${stamp}" ]] && echo yes || echo no )" "yes"
  # A later login with the list unchanged runs nothing
  : > "${LOG}"
  run -P > /dev/null 2>&1
  check "a login with the list unchanged does not run cargo" "$( calls 'cargo' )" "0"
  # Removing the binary (and so the crate) is put back on the next login that finds the stamp stale
  rm -f "${H}/.cargo/bin/xcp" "${stamp}"
  : > "${LOG}"
  run -P > /dev/null 2>&1
  check "a crate that is missing again is reinstalled" "$( calls 'cargo install --locked xcp' )" "1"
  rm -f "${STUBS}/cargo"
}

test_atuin_is_opt_in () {
  new_home
  local f
  for f in "${ROOT}"/files/packages/*; do
    check "${f:t} does not list atuin (it records your commands, so it is only installed when asked for)" "$( grep -c -x 'atuin' "${f}" )" "0"
  done
  : > "${LOG}"
  check "by default a login does not touch atuin" "$( atuin_state )" "flags=[none]"
  check "and runs nothing" "$( calls 'atuin' )" "0"
  check "and the official install script is never part of the code (it signs you up to a sync service)" "$( grep -c -E 'setup\.atuin\.sh|ATUIN_INSTALL_URL' "${SRC}" | awk '{print ($1 > 0) ? "present" : "absent"}' )" "absent"
}

test_atuin_setup () {
  new_home
  EXTRA_ENV=( INSTALL_ATUIN=true ); : > "${LOG}"
  check "when asked for, its init is used, with the up arrow left to history search" "$( atuin_state )" "flags=[init zsh --disable-up-arrow]"
  check "one init call to build the cache" "$( calls 'atuin init zsh' )" "1"
  : > "${LOG}"
  check "later logins use the cache and do not run atuin to build it" "$( atuin_state ) $( calls 'atuin init' )" "flags=[init zsh --disable-up-arrow] 0"
  EXTRA_ENV=( INSTALL_ATUIN=true ATUIN_BIND_UP=true ); : > "${LOG}"
  check "ATUIN_BIND_UP=true gives atuin the up arrow, and the cache follows the option at once (not stale)" "$( atuin_state )" "flags=[init zsh]"
  check "with a cache of its own for each" "$( nfiles "${H}/.ussuri/cache/*atuin*" )" "2"
  EXTRA_ENV=( INSTALL_ATUIN=true DO_CACHE_INIT=false ); : > "${LOG}"
  atuin_state > /dev/null; atuin_state > /dev/null
  check "DO_CACHE_INIT=false runs init every time" "$( calls 'atuin init zsh' )" "2"
  EXTRA_ENV=()
}

test_atuin_never_syncs () {
  new_home
  EXTRA_ENV=( INSTALL_ATUIN=true ); : > "${LOG}"
  run -W atuin > /dev/null 2>&1; run > /dev/null 2>&1
  EXTRA_ENV=()
  check "ussuri never registers, logs in or syncs" "$( grep -c -E '^atuin (register|login|sync|account|key)' "${LOG}" )" "0"
}

test_atuin_install () {
  make_linux_stubs
  local row manager osid want out
  # How it is installed: only where atuin's own docs list a package. Not installed: the stub is out of the way
  new_home; mv "${STUBS}/atuin" "${TMP}/atuin.stub"
  EXTRA_ENV=( INSTALL_ATUIN=true ); : > "${LOG}"
  run > /dev/null 2>&1
  check "macOS: it is installed with brew" "$( grep -c '^brew install atuin$' "${LOG}" )" "1"
  for row in 'pacman arch ^'"${SUDO_WORD// /.}"'pacman.--noconfirm.--needed.-S.atuin$' 'nix nixos ^nix.profile.install.nixpkgs#atuin$'; do
    set -- ${=row}; manager="$1"; osid="$2"; want="$3"
    new_home; print -r -- "ID=${osid}" > "${TMP}/os-release"; print -r -- "git" > "${H}/.ussuri/${manager}.list"
    EXTRA_ENV=( INSTALL_ATUIN=true DO_FONTS_CHECK=false USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); : > "${LOG}"
    run > /dev/null 2>&1
    check "${manager}: it is installed with ${manager}" "$( grep -c -E "${want//./ }" "${LOG}" | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  done
  for row in 'apt ubuntu' 'dnf fedora' 'apk alpine'; do
    set -- ${=row}; manager="$1"; osid="$2"
    new_home; print -r -- "ID=${osid}" > "${TMP}/os-release"; print -r -- "git" > "${H}/.ussuri/${manager}.list"
    EXTRA_ENV=( INSTALL_ATUIN=true DO_FONTS_CHECK=false USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" ); : > "${LOG}"
    out=$( run 2>&1 )
    check "${manager}: nothing is installed (atuin's docs list no package for it), and it says what to do" "$( grep -c -E 'install atuin|add atuin|install .*atuin' "${LOG}" ):$( print -r -- "${out}" | grep -c 'cargo install atuin --locked' )" "0:1"
  done
  EXTRA_ENV=()
  mv "${TMP}/atuin.stub" "${STUBS}/atuin"
}

test_atuin_import () {
  new_home
  EXTRA_ENV=( INSTALL_ATUIN=true ); : > "${LOG}"
  run > /dev/null 2>&1
  check "a login never imports history" "$( grep -c '^atuin import' "${LOG}" )" "0"
  run -W atuin > /dev/null 2>&1
  check "--tool atuin imports the existing history, once" "$( grep -c '^atuin import auto$' "${LOG}" )" "1"
  : > "${LOG}"
  run -W atuin > /dev/null 2>&1
  check "and not again" "$( grep -c '^atuin import' "${LOG}" )" "0"
  new_home; : > "${LOG}"
  EXTRA_ENV=( ATUIN_IMPORT=false )
  run -W atuin > /dev/null 2>&1
  check "ATUIN_IMPORT=false skips it" "$( grep -c '^atuin import' "${LOG}" )" "0"
  new_home; : > "${LOG}"
  EXTRA_ENV=()
  out=$( run -W atuin --dryrun --verbose 2>&1 )
  check "--dryrun shows the import without doing it" "$( print -r -- "${out}" | grep -c 'Executing: *atuin import auto' ):$( grep -c '^atuin import' "${LOG}" )" "1:0"
}

test_atuin_keys () {
  load_function bind_history_search
  zle -N history-substring-search-up true 2> /dev/null; zle -N history-substring-search-down true 2> /dev/null
  INSTALL_ATUIN=false ATUIN_BIND_UP=false
  bind_history_search
  check "history search has the up arrow when atuin does not" "$( bindkey | grep -c 'history-substring-search-up' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  bindkey -r '^[[A' '^[OA' '^[[B' '^[OB' 2> /dev/null
  INSTALL_ATUIN=true ATUIN_BIND_UP=true
  bind_history_search
  check "but leaves the arrow keys alone when atuin was given them" "$( bindkey | grep -c 'history-substring-search' )" "0"
  INSTALL_ATUIN=true ATUIN_BIND_UP=false
  bind_history_search
  check "and not when atuin was told to leave them" "$( bindkey | grep -c 'history-substring-search-up' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  unset INSTALL_ATUIN ATUIN_BIND_UP
}

test_cached_eval_key () {
  load_function cached_eval
  WORK_DIR="${TMP}/ce"; DO_CACHE_INIT=true
  mkdir -p "${WORK_DIR}"
  print -r -- '#!/bin/sh' > "${TMP}/fake-tool"; chmod +x "${TMP}/fake-tool"
  cached_eval "${TMP}/fake-tool" "print -r -- 'export A=1'"
  cached_eval "${TMP}/fake-tool" "print -r -- 'export A=2'"
  check "the same tool with a different command has its own cache, so changing an option is not served stale" "$( ls "${WORK_DIR}/cache" | wc -l | tr -d ' ' )" "2"
  unset WORK_DIR DO_CACHE_INIT
}

test_doctor_atuin () {
  healthy_home
  local out
  out=$( run --doctor 2>&1 )
  check "doctor says nothing about atuin when it was not asked for" "$( print -r -- "${out}" | grep -c -i atuin )" "0"
  EXTRA_ENV=( INSTALL_ATUIN=true )
  out=$( run --doctor 2>&1 )
  check "when it is asked for and installed it is ok" "$( print -r -- "${out}" | grep -c 'ok.*atuin' )" "1"
  mv "${STUBS}/atuin" "${TMP}/atuin.stub"
  out=$( run --doctor 2>&1 )
  mv "${TMP}/atuin.stub" "${STUBS}/atuin"
  EXTRA_ENV=()
  check "and a warning with how to get it when it is not" "$( print -r -- "${out}" | grep -c 'warn.*atuin.*not installed' )" "1"
}

test_network_clones_are_blocked () {
  new_home
  : > "${LOG}"
  local out rc
  out=$( env -i HOME="${H}" PATH="${STUBS}:/usr/bin:/bin" git clone --depth 1 https://github.com/ryanoasis/nerd-fonts.git "${TMP}/never" 2>&1 ); rc=$?
  check "a clone over the network is refused in the sandbox" "${rc}:$( [[ -e "${TMP}/never" ]] && echo cloned || echo refused )" "1:refused"
  check "and logged, so it is visible" "$( grep -c 'BLOCKED' "${LOG}" )" "1"
  check "ordinary git still works" "$( env -i HOME="${H}" PATH="${STUBS}:/usr/bin:/bin" git --version 2>&1 | grep -c 'git version' )" "1"
  # A login on Linux would clone nerd-fonts for the fonts check: it must fail fast and quietly here, not download
  print -r -- "ID=ubuntu" > "${TMP}/os-release"
  : > "${LOG}"
  EXTRA_ENV=( USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" )
  perl -e 'alarm 60; exec @ARGV' env -i HOME="${H}" USER=tester PATH="${TEST_PATH_PREFIX}${STUBS}:/usr/bin:/bin:/usr/sbin:/sbin" "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh "${SCRIPT}" > /dev/null 2>&1
  check "a Linux login tries the fonts clone and is stopped by the guard, quickly" "$( grep -c 'nerd-fonts.*BLOCKED' "${LOG}" )" "1"
  EXTRA_ENV=()
}

test_init_cache () {
  new_home
  run > /dev/null 2>&1
  : > "${LOG}"
  run > /dev/null 2>&1
  check "second login does not run rbenv" "$( calls 'rbenv' )" "0"
  check "second login does not run pyenv" "$( calls 'pyenv' )" "0"
  local cache
  cache=( "${H}"/.ussuri/cache/*rbenv* )
  check "rehash is left out of the cache" "$( grep -c rehash "${cache[1]}" )" "0"
  EXTRA_ENV=( DO_CACHE_INIT=false ); : > "${LOG}"
  run > /dev/null 2>&1
  EXTRA_ENV=()
  check "DO_CACHE_INIT=false runs the init command" "$( [[ $( calls 'rbenv init' ) -gt 0 ]] && echo yes || echo no )" "yes"
}

test_exp_env () {
  local saved_path=( "${path[@]}" )
  handle_output () { :; }
  load_function exp_env
  PATH="/usr/local/bin:/bin"
  exp_env PATH /usr/bin
  exp_env PATH /bin
  check "PATH adds new entries once" "${PATH}" "/usr/local/bin:/bin:/usr/bin"
  exp_env PATH /opt/new
  exp_env PATH /opt/new
  check "PATH array gets no duplicates" "${path[(I)/opt/new]}" "$(( ${#path} ))"
  LDFLAGS="-L /usr/local/lib"
  exp_env LDFLAGS /usr/lib
  exp_env LDFLAGS /usr/lib
  check "LDFLAGS is matched by whole entry" "${LDFLAGS}" "-L /usr/local/lib -L /usr/lib"
  unset LDFLAGS
  path=( "${saved_path[@]}" )
}

test_linux_id () {
  verbose_message () { :; }
  load_function set_env
  load_function set_linux_id
  local file="${TMP}/os-release" row want
  # os-release ID, ID_LIKE -> expected LSB_ID and PKG_MANAGER
  for row in \
    'ubuntu||Ubuntu:apt' \
    'debian||Debian:apt' \
    'linuxmint|ubuntu debian|Linuxmint:apt' \
    'pop|ubuntu debian|Pop:apt' \
    'arch||Arch:pacman' \
    'endeavouros|arch|EndeavourOS:pacman' \
    'manjaro|arch|Manjaro:pacman' \
    'fedora||Fedora:dnf' \
    'rocky|rhel centos fedora|Rocky:dnf' \
    'alpine||Alpine:apk' \
    'nixos||Nixos:nix' \
    'opensuse-leap|suse opensuse|Opensuse-Leap:' ; do
    print -r -- "ID=\"${row%%|*}\"" > "${file}"
    local like="${${row#*|}%%|*}"
    [[ -n "${like}" ]] && print -r -- "ID_LIKE=\"${like}\"" >> "${file}"
    want="${row##*|}"
    unset OS_RELEASE_FILE PKG_MANAGER LSB_ID
    OS_RELEASE_FILE="${file}"
    set_linux_id
    check "os-release ${row%%|*}${like:+ (like ${like})}" "${LSB_ID}:${PKG_MANAGER}" "${want}"
  done
  unset OS_RELEASE_FILE PKG_MANAGER LSB_ID
  print -r -- 'ID=ubuntu' > "${file}"
  OS_RELEASE_FILE="${file}" PKG_MANAGER="nix"
  set_linux_id
  check "PKG_MANAGER set beforehand is respected" "${PKG_MANAGER}" "nix"
  unset OS_RELEASE_FILE PKG_MANAGER LSB_ID
}

test_packages () {
  new_home
  grep -v -E '^(ansible|autoconf)$' "${ROOT}/files/packages/macos.brew" | sed 's#.*/##' > "${TMP}/installed.txt"
  cat "${TMP}/installed.txt" "${TMP}/shipped-casks.txt" > "${H}/.ussuri/brew.list"
  check "dry run proposes exactly the missing packages" "$( run -P --dryrun --verbose 2>&1 | grep -E 'Executing: +brew install' | sed 's/.*install //' | tr '\n' ' ' )" "ansible autoconf "
  : > "${LOG}"
  run -P > /dev/null 2>&1
  check "installs the missing packages" "$( calls 'brew install' )" "2"
  check "no stamp while the installed list is still incomplete" "$( [[ -f "${H}/.ussuri/macos.brew.sum" ]] && echo stamped || echo none )" "none"
  sed 's#.*/##' "${ROOT}/files/packages/macos.brew" > "${TMP}/installed.txt"
  run -P > /dev/null 2>&1
  check "stamp once everything is installed" "$( [[ -f "${H}/.ussuri/macos.brew.sum" ]] && echo stamped || echo none )" "stamped"
  printf 'hashicorp/tap/terraform\n# comment\n\nfoo\n' > "${H}/.ussuri/files/packages/macos.brew"
  printf 'terraform\nfoo\n' > "${H}/.ussuri/brew.list"
  cat "${TMP}/shipped-casks.txt" >> "${H}/.ussuri/brew.list"
  cp "${H}/.ussuri/brew.list" "${TMP}/installed.txt"
  : > "${LOG}"
  run -P > /dev/null 2>&1
  check "tap prefixes, comments and blank lines are handled" "$( calls 'brew install' )" "0"
}

test_sudoers () {
  new_home
  check "sudoers check is off for manual runs" "$( run --dryrun --verbose 2>&1 | grep -c 'Checking:.*sudoers\|Notice.*sudoers' )" "0"
  [[ -x /usr/sbin/visudo ]] || { print "  skip  sudoers install (no visudo)"; return }
  rm -f "${TMP}/sudoers.out"
  run -s > /dev/null 2>&1
  check "entry is validated and installed" "$( cat "${TMP}/sudoers.out" 2> /dev/null )" "$( id -un ) ALL=(ALL) NOPASSWD:ALL"
  check "with mode 0440" "$( stat -c %a "${TMP}/sudoers.out" 2> /dev/null || stat -f %Lp "${TMP}/sudoers.out" )" "440"
  rm -f "${TMP}/sudoers.out"
  run -s -S 'ALL=(ALL NOPASSWD ALL ((' > /dev/null 2>&1
  check "a malformed entry is rejected before install" "$( [[ -e "${TMP}/sudoers.out" ]] && echo installed || echo rejected )" "rejected"
}

test_updater () {
  new_home
  local live="${TMP}/live" remote="${TMP}/remote"
  mkdir -p "${live}" "${remote}"
  cp "${SCRIPT}" "${live}/ussuri.zsh"
  sed 's/^# Version: .*/# Version: 9.9.9/' "${SCRIPT}" > "${remote}/ussuri.zsh"
  print -r -- "Current Version: 9.9.9" > "${remote}/README.md"
  local out
  out=$( EXTRA_ENV=( README_URL="file://${remote}/README.md" ); SCRIPT="${live}/ussuri.zsh"; run -C 2>&1 )
  check "-C reports a newer remote" "$( print -r -- "${out}" | grep -c 'Remote version: 9.9.9' )" "1"
  ( EXTRA_ENV=( SCRIPT_URL="file://${remote}/ussuri.zsh" UPDATE_URL="file://${remote}/no-archive.tgz" ); SCRIPT="${live}/ussuri.zsh"; run -U --dryrun > /dev/null 2>&1 )
  check "-U --dryrun does not replace the script" "$( grep -m1 '^# Version:' "${live}/ussuri.zsh" | awk '{print $3}' )" "$( grep -m1 '^# Version:' "${SRC}" | awk '{print $3}' )"
  ( EXTRA_ENV=( SCRIPT_URL="file://${remote}/ussuri.zsh" UPDATE_URL="file://${remote}/no-archive.tgz" ); SCRIPT="${live}/ussuri.zsh"; run -U > /dev/null 2>&1 )
  check "-U replaces it" "$( grep -m1 '^# Version:' "${live}/ussuri.zsh" | awk '{print $3}' )" "9.9.9"
  check "and keeps a backup" "$( nfiles "${H}/.ussuri/ussuri.zsh.*" )" "1"
  cp "${SCRIPT}" "${live}/ussuri.zsh"
  { sed 's/^# Version: .*/# Version: 9.9.9/' "${SCRIPT}"; print 'if [ then'; } > "${remote}/ussuri.zsh"
  ( EXTRA_ENV=( SCRIPT_URL="file://${remote}/ussuri.zsh" UPDATE_URL="file://${remote}/no-archive.tgz" ); SCRIPT="${live}/ussuri.zsh"; run -U > /dev/null 2>&1 )
  check "a download that does not parse is refused" "$( grep -m1 '^# Version:' "${live}/ussuri.zsh" | awk '{print $3}' )" "$( grep -m1 '^# Version:' "${SRC}" | awk '{print $3}' )"
}

test_claude_title () {
  new_home
  local out
  out=$( env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "${CLAUDE_CODE_DISABLE_TERMINAL_TITLE-unset}"' zsh "${SCRIPT}" 2> /dev/null | tail -1 )
  check "a login stops Claude Code setting the title" "${out}" "1"
  out=$( env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm CLAUDE_CODE_DISABLE_TERMINAL_TITLE=0 \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "${CLAUDE_CODE_DISABLE_TERMINAL_TITLE-unset}"' zsh "${SCRIPT}" 2> /dev/null | tail -1 )
  check "a value you set is kept" "${out}" "0"
  out=$( env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERMINAL_TITLE=none \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "${CLAUDE_CODE_DISABLE_TERMINAL_TITLE-unset}"' zsh "${SCRIPT}" 2> /dev/null | tail -1 )
  check "TERMINAL_TITLE=none leaves it alone" "${out}" "unset"
}

test_rbenv_pyenv () {
  new_home
  mkdir -p "${H}/.rbenv/versions/3.4.2" "${H}/.pyenv/versions/3.13.1"
  local out
  out=$( cd "${H}" && EXTRA_ENV=( RUBY_VER=3.4.2 PYTHON_VER=3.13.1 ); run -r -p --dryrun --verbose 2>&1 | grep -E 'Executing: +(rbenv|pyenv) (install|global|local)' )
  check "installed versions are set global, never local" "$( print -r -- "${out}" | sed 's/Executing: *//' | sort | tr '\n' ',' )" "pyenv global 3.13.1,rbenv global 3.4.2,"
  check "nothing is written to the working directory" "$( ls -a "${H}" | grep -c -E 'ruby-version|python-version' )" "0"
}

test_confirm () {
  command -v python3 > /dev/null 2>&1 || { print "  skip  confirm (no python3)"; return }
  new_home
  local out
  out=$( run_on_tty n --defaults --confirm 2>&1 )
  check "answering n on a terminal runs nothing" "$( calls 'defaults write' )" "0"
  check "the prompt shows the command even without --verbose" "$( print -r -- "${out}" | grep -c 'Execute: defaults write' | awk '{print ($1 > 0) ? "yes" : "no"}' )" "yes"
  rm -rf "${H}/.ussuri/defaults.stamp"; : > "${LOG}"
  run_on_tty y --defaults --confirm > /dev/null 2>&1
  check "answering y runs it" "$( [[ $( calls 'defaults write' ) -gt 100 ]] && echo yes || echo no )" "yes"
  : > "${LOG}"
  run_limited --defaults --confirm < /dev/null > /dev/null 2>&1
  check "with no terminal it neither hangs nor runs anything" "$( calls 'defaults write' )" "0"
}


test_login_starts_no_subshells () {
  # The shell's own forks: a $(...), a pipeline or a subshell is a process the shell starts, and it is not an
  # external command, so the spies above do not see it. A DEBUG trap records the process each command runs in
  # ($sysparams[pid]), and the trap is not affected by a command's stderr being sent to /dev/null (which hides xtrace
  # inside execute_command). A steady login runs in one process. The check is only worth something if it sees a
  # subshell, so a login with nothing cached must show more
  healthy_home
  local zdot="${TMP}/zdot" trace="${TMP}/trace.txt"
  mkdir -p "${zdot}"
  print -r -- 'zmodload zsh/system' > "${zdot}/.zshenv"
  print -r -- "TRAPDEBUG () { print -r -- \"\$sysparams[pid]\" >> ${trace} }" >> "${zdot}/.zshenv"
  EXTRA_ENV=( ZDOTDIR="${zdot}" )
  run > /dev/null 2>&1
  run > /dev/null 2>&1
  rm -f "${trace}"
  run > /dev/null 2>&1
  local pids=$( sort -u "${trace}" | wc -l | tr -d ' ' )
  check "the trace has the commands in it" "$( [[ $( wc -l < "${trace}" ) -gt 1000 ]] && echo yes || echo no )" "yes"
  check "a steady login runs in one process, so starts no subshell" "${pids}" "1"
  rm -rf "${H}/.ussuri/cache"; rm -f "${trace}"
  run > /dev/null 2>&1
  check "(and a login with nothing cached starts some, so the check can see them)" "$( [[ $( sort -u "${trace}" | wc -l ) -gt 1 ]] && echo yes || echo no )" "yes"
  EXTRA_ENV=()
  # Linux: a real install leaves the nerd fonts checkout behind, so the fonts step does not clone on a steady login
  print -r -- 'ID=ubuntu' > "${TMP}/os-release"; print -r -- 'ID_LIKE=debian' >> "${TMP}/os-release"
  EXTRA_ENV=( ZDOTDIR="${zdot}" USSURI_OS=linux OS_RELEASE_FILE="${TMP}/os-release" )
  mkdir -p "${H}/.ussuri/nerd-fonts"
  run > /dev/null 2>&1
  run > /dev/null 2>&1
  rm -f "${trace}"
  run > /dev/null 2>&1
  check "a steady Linux login runs in one process too" "$( sort -u "${trace}" | wc -l | tr -d ' ' )" "1"
  EXTRA_ENV=()
}

test_timing_budget () {
  # The least total of five timed logins (the least is the run the machine disturbed least) stays under a second.
  # A steady login is about 30 ms here, so this catches a step that waits on the network or does a big job, not a
  # small slowdown, and a noisy runner does not fail it
  healthy_home
  run > /dev/null 2>&1
  run > /dev/null 2>&1
  local i ms least=""
  for (( i = 1; i <= 5; i++ )); do
    ms=$( run --timing 2>&1 | awk '/^  total/ {print $2}' )
    if [[ -z "${least}" ]] || (( ms < least )); then
      least=${ms}
    fi
  done
  check "the total of a timed login was read" "$( [[ "${least}" == <-> || "${least}" == <->.<-> ]] && echo yes || echo no )" "yes"
  check "the least of five timed logins is under a second" "$( (( least < 1000 )) && echo yes || echo no )" "yes"
}

test_timing_deferred () {
  # --timing with turbo mode: zinit's .zinit-run-task loads each deferred plugin, and the wrapper records each load by
  # name. The report is printed at the first prompt after the queue has run, slowest first, and only then
  local out
  out=$( zmodload zsh/datetime; DO_TIMING=true; ZINIT_RUN=(); TIMING_DEFERRED_NAMES=(); TIMING_DEFERRED_SECONDS=()
    load_function timing_deferred_report
    TIMING_DEFERRED_NAMES=( a/b c/d a/b ); TIMING_DEFERRED_SECONDS=( 0.010 0.002 0.005 )
    ZINIT_RUN=( queued ); timing_deferred_report; print -r -- "queued: nothing printed above this line"
    ZINIT_RUN=(); timing_deferred_report )
  check "nothing is printed while zinit still has tasks queued" "$( print -r -- "${out}" | grep -c 'Deferred' )" "1"
  check "the report lists each plugin's loads together, slowest first" "$( print -r -- "${out}" | grep -E '^  [a-z]/' | awk '{print $1}' | tr '\n' ' ' )" "a/b c/d "
  check "with the time in milliseconds" "$( print -r -- "${out}" | grep -E '^  a/b ' | awk '{print $2}' )" "15.0"
  check "and the total" "$( print -r -- "${out}" | grep -E '^  all the deferred plugins' | awk '{print $NF}' )" "17.0"
  out=$( zmodload zsh/datetime; DO_TIMING=true; ZINIT_RUN=(); TIMING_DEFERRED_NAMES=( x/y ); TIMING_DEFERRED_SECONDS=( 0.001 )
    load_function timing_deferred_report; autoload -Uz add-zsh-hook; add-zsh-hook precmd timing_deferred_report
    timing_deferred_report; print -r -- "still a hook: ${precmd_functions[(Ie)timing_deferred_report]:-0}" )
  check "the hook removes itself once it has printed" "$( print -r -- "${out}" | grep -c 'still a hook: 0' )" "1"
  out=$( zmodload zsh/datetime; DO_TIMING=true; ZINIT_RUN=(); TIMING_DEFERRED_NAMES=(); TIMING_DEFERRED_SECONDS=()
    load_function timing_deferred_report; timing_deferred_report )
  check "nothing is printed before any plugin has loaded" "$( [[ -z "${out}" ]] && echo none || echo printed )" "none"
  out=$( zmodload zsh/datetime; DO_TIMING=true; TIMING_DEFERRED_NAMES=(); TIMING_DEFERRED_SECONDS=()
    .zinit-run-task () { return 5 }
    load_function timing_wrap_zinit_tasks
    timing_wrap_zinit_tasks
    .zinit-run-task 2 p 0 0 _ "zsh-users/unload" ""; print -r -- "unload rc=$? names=${#TIMING_DEFERRED_NAMES}"
    .zinit-run-task 1 p 0 0 _ "zsh-users/load-a" ""; print -r -- "wait rc=$? names=${#TIMING_DEFERRED_NAMES} name=${TIMING_DEFERRED_NAMES[1]}"
    add-zsh-hook -d precmd timing_deferred_report )
  check "the wrapper keeps the status of the untimed call" "$( print -r -- "${out}" | grep -c 'rc=5' )" "2"
  check "it records the wait and load passes by plugin, and not the unloads" "$( print -r -- "${out}" | grep -c 'names=0' )" "1"
  check "and the name is the plugin's (unquoted)" "$( print -r -- "${out}" | grep -c 'name=zsh-users/load-a' )" "1"
}

test_terminal_font () {
  new_home
  : > "${LOG}"
  # An osascript stub that keeps the profile's font in ${TMP}/terminal.state (profile|font|size): it answers the
  # read (the script returns the font) and records the write (the script sets it), and logs every call
  sed "s#__LOG__#${LOG}#; s#__TMP__#${TMP}#" > "${STUBS}/osascript" << 'EOF'
#!/bin/sh
echo "osascript $*" >> __LOG__
S=__TMP__/terminal.state
case "$*" in
  *"set font size"*)
    shift $(( $# - 3 ))
    printf '%s|%s|%s\n' "$1" "$2" "$3" > "$S" ;;
  *"return (font name"*)
    for a; do p="$a"; done
    line=$( cat "$S" 2> /dev/null )
    case "$line" in "$p|"*) printf '%s\n' "${line#"$p|"}" ;; *) exit 1 ;; esac ;;
esac
exit 0
EOF
  chmod +x "${STUBS}/osascript"
  login () {
    env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERM_PROGRAM="$1" TERMINAL_LOGGING=false \
      PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1' zsh "${SCRIPT}" > /dev/null 2>&1
  }
  print -r -- "Clear Dark|Menlo-Regular|14" > "${TMP}/terminal.state"
  login ""
  check "another terminal is left alone" "$( cat "${TMP}/terminal.state" )" "Clear Dark|Menlo-Regular|14"
  check "and Terminal.app is not asked" "$( calls osascript )" "0"
  login Apple_Terminal
  check "a login in Terminal.app sets the profile's font and size" "$( cat "${TMP}/terminal.state" )" "Clear Dark|FiraCodeNF-Reg|12"
  check "and writes it once" "$( grep -c 'set font name' "${LOG}" )" "1"
  login Apple_Terminal
  check "a second login within the day does not ask Terminal again (the first login read and wrote, and read the default profile)" "$( calls osascript )" "3"
  rm -f "${H}/.ussuri/terminal.stamp"
  login Apple_Terminal
  check "a check with the font right reads it but does not write" "$( grep -c 'set font name' "${LOG}" )" "1"
  check "and records the check" "$( [[ -f "${H}/.ussuri/terminal.stamp" ]] && print yes )" "yes"
  print -r -- "Clear Dark|Menlo-Regular|14" > "${TMP}/terminal.state"
  rm -f "${H}/.ussuri/terminal.stamp"
  login Apple_Terminal
  check "a font that has drifted is set again" "$( cat "${TMP}/terminal.state" )" "Clear Dark|FiraCodeNF-Reg|12"
  print -r -- "Other|Menlo-Regular|14" > "${TMP}/terminal.state"
  rm -f "${H}/.ussuri/terminal.stamp"
  login Apple_Terminal
  check "a missing profile is not written to" "$( cat "${TMP}/terminal.state" )" "Other|Menlo-Regular|14"
  check "and does not fail the login" "$( [[ -f "${H}/.ussuri/terminal.stamp" ]] && print yes )" "yes"
}

test_terminal_logging () {
  new_home
  : > "${LOG}"
  # A script stub that logs its arguments and the session variable, and exits (so the shell it replaces is gone)
  sed "s#__LOG__#${LOG}#" > "${STUBS}/script" << 'EOF'
#!/bin/sh
echo "script $* session=${USSURI_SESSION_LOG}" >> __LOG__
exit 0
EOF
  chmod +x "${STUBS}/script"
  login () {
    env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERM_PROGRAM="$1" "${@:2}" \
      PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1' zsh "${SCRIPT}" > /dev/null 2>&1
  }
  login Apple_Terminal
  check "logging is on by default in Terminal.app" "$( calls script )" "1"
  : > "${LOG}"
  login Apple_Terminal TERMINAL_LOGGING=false
  check "TERMINAL_LOGGING=false turns it off" "$( calls script )" "0"
  login "" TERMINAL_LOGGING=true
  check "another terminal is not logged" "$( calls script )" "0"
  login iTerm.app
  check "iTerm2 is not wrapped in script (it logs natively)" "$( calls script )" "0"
  login ghostty
  check "Ghostty is logged by default" "$( calls script )" "1"
  check "Ghostty logs are named ghostty-" "$( nfiles "${H}/.ussuri/logs/ghostty-*.log" )" "1"
  : > "${LOG}"
  rm -rf "${H}/.ussuri/logs"
  : > "${LOG}"
  rm -rf "${H}/.ussuri/logs"
  login Apple_Terminal TERMINAL_LOGGING=true
  check "Terminal.app with TERMINAL_LOGGING=true starts script once" "$( calls script )" "1"
  check "it appends to a session file in the logs folder" "$( grep -c "^script -q -a ${H}/.ussuri/logs/terminal-[0-9-]*-[0-9]*.log " "${LOG}" )" "1"
  check "and tells the shell it started under it" "$( grep -c "session=${H}/.ussuri/logs/terminal-" "${LOG}" )" "1"
  check "the session file exists" "$( nfiles "${H}/.ussuri/logs/terminal-*.log" )" "1"
  check "the folder is private" "$( stat -c '%a' "${H}/.ussuri/logs" 2> /dev/null || stat -f '%Lp' "${H}/.ussuri/logs" )" "700"
  check "and the file" "$( stat -c '%a' ${H}/.ussuri/logs/terminal-*.log 2> /dev/null || stat -f '%Lp' ${H}/.ussuri/logs/terminal-*.log )" "600"
  login Apple_Terminal TERMINAL_LOGGING=true USSURI_SESSION_LOG=/x/already.log
  check "a shell already under script does not start another" "$( calls script )" "1"
  login Apple_Terminal TERMINAL_LOGGING=true
  check "each new session gets its own file" "$( nfiles "${H}/.ussuri/logs/terminal-*.log" )" "2"
  rm -f "${STUBS}/script"
}

test_iterm_logging () {
  if [[ ! -x /usr/libexec/PlistBuddy ]]; then
    print -r -- "  skip  PlistBuddy is not here (macOS only)"
    return
  fi
  new_home
  : > "${LOG}"
  # A fixture standing in for com.googlecode.iterm2: two profiles, the default one (G2) second, with logging off
  local fixture="${H}/iterm-fixture.plist" orig
  cat > "${fixture}" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Default Bookmark Guid</key><string>G2</string>
<key>New Bookmarks</key><array>
<dict><key>Guid</key><string>G1</string><key>Name</key><string>Other</string></dict>
<dict><key>Guid</key><string>G2</string><key>Name</key><string>Default</string><key>Plain Text Logging</key><integer>0</integer></dict>
</array>
</dict></plist>
EOF
  # A defaults stub that exports and imports the fixture, answers the default profile's Guid, and logs each call
  orig=$(<"${STUBS}/defaults")
  sed "s#__LOG__#${LOG}#; s#__FIXTURE__#${fixture}#" > "${STUBS}/defaults" << 'EOF'
#!/bin/sh
echo "defaults $*" >> __LOG__
case "$1" in
  read) if [ "$3" = "Default Bookmark Guid" ]; then echo G2; exit 0; fi; exit 1 ;;
  export) cp __FIXTURE__ "$3"; exit 0 ;;
  import) cp "$3" __FIXTURE__; echo "imported" >> __LOG__; exit 0 ;;
  write) exit 0 ;;
esac
exit 1
EOF
  # A pgrep stub: iTerm2 counts as running only when FAKE_ITERM is set
  cat > "${STUBS}/pgrep" << 'EOF'
#!/bin/sh
[ -n "${FAKE_ITERM}" ] && exit 0
exit 1
EOF
  chmod +x "${STUBS}/pgrep"
  login () {
    env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERMINAL_LOGGING=false ITERM2_FONT= "$@" \
      PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1' zsh "${SCRIPT}" > /dev/null 2>&1
  }
  local pb=/usr/libexec/PlistBuddy
  login
  check "the default profile's Automatically Log is set" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Automatically\\ Log" "${fixture}" 2> /dev/null )" "1"
  check "and Plain Text Logging, which was 0" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Plain\\ Text\\ Logging" "${fixture}" 2> /dev/null )" "1"
  check "the other profile is left alone" "$( "${pb}" -c "Print :New\\ Bookmarks:0:Name" "${fixture}" 2> /dev/null )" "Other"
  check "the settings are imported once" "$( grep -c '^imported' "${LOG}" )" "1"
  check "the original is kept for putting back by hand" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Plain\\ Text\\ Logging" "${H}/.ussuri/iterm2-before-logging.plist" 2> /dev/null )" "0"
  check "logs go to ~/.ussuri/logs" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Log\\ Directory" "${fixture}" 2> /dev/null )" "${H}/.ussuri/logs"
  check "log file names start with iterm-" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Log\\ Filename\\ Format" "${fixture}" 2> /dev/null )" 'iterm-\(creationTimeString).\(profileName).\(termid).\(iterm2.pid).\(autoLogId).log'
  check "the logs folder is private (700)" "$( stat -c '%a' "${H}/.ussuri/logs" 2> /dev/null || stat -f '%Lp' "${H}/.ussuri/logs" )" "700"
  # A log that is 644 and a folder that is 755 (as iTerm2 would leave them) are put right by the next login
  print -r -- "session" > "${H}/.ussuri/logs/20261203_210000.Default.log"
  chmod 644 "${H}/.ussuri/logs/20261203_210000.Default.log"
  chmod 755 "${H}/.ussuri/logs"
  login
  check "a loose log is made 600 at login" "$( stat -c '%a' "${H}/.ussuri/logs/20261203_210000.Default.log" 2> /dev/null || stat -f '%Lp' "${H}/.ussuri/logs/20261203_210000.Default.log" )" "600"
  check "and a loose logs folder 700" "$( stat -c '%a' "${H}/.ussuri/logs" 2> /dev/null || stat -f '%Lp' "${H}/.ussuri/logs" )" "700"
  check "the check is recorded" "$( [[ -f "${H}/.ussuri/iterm.stamp" ]] && print yes )" "yes"
  rm -f "${H}/.ussuri/iterm.stamp"
  login
  check "a profile that is already on is not imported again" "$( grep -c '^imported' "${LOG}" )" "1"
  "${pb}" -c "Set :New\\ Bookmarks:1:Plain\\ Text\\ Logging 0" "${fixture}" > /dev/null 2>&1
  rm -f "${H}/.ussuri/iterm.stamp"
  login FAKE_ITERM=1
  check "with iTerm2 running nothing is changed" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Plain\\ Text\\ Logging" "${fixture}" 2> /dev/null )" "0"
  check "and the check is recorded, so a login inside iTerm2 does not ask pgrep each time" "$( [[ -f "${H}/.ussuri/iterm.stamp" ]] && print yes || print no )" "yes"
  check "and the profile is left as it was" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Plain\\ Text\\ Logging" "${fixture}" 2> /dev/null )" "0"
  print -r -- "${orig}" > "${STUBS}/defaults"
  rm -f "${STUBS}/pgrep"
}

test_log_guard () {
  new_home
  local out
  out=$( env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERM_PROGRAM=Apple_Terminal TERMINAL_THEME= USSURI_SESSION_LOG=/x/already.log \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
lines=( "cat ~/.ussuri/logs/a.log" "tail -f ${HOME}/.ussuri/logs/a.log" "ls ~/.ussuri/logs" "cat notes.txt" "less ~/.ussuri/logs/a.log | head" "rm ~/.ussuri/logs/old.log.gz" )
for l in "${lines[@]}"; do ussuri_log_refused "$l"; print -rn -- "$? "; done
print -r -- "widget=${widgets[accept-line]}"' zsh "${SCRIPT}" 2> /dev/null | tail -1 )
  check "a line that reads the log folder is refused, and ls or rm are not" "${out%% widget=*}" "0 0 1 1 0 1"
  check "the guard is the accept-line widget in a logged session" "${out##*widget=}" "user:ussuri_accept_line"
  out=$( env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERM_PROGRAM=Apple_Terminal TERMINAL_THEME= TERMINAL_LOGGING=false \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "widget=${widgets[accept-line]}"' zsh "${SCRIPT}" 2> /dev/null | tail -1 )
  check "outside a logged session the accept-line widget is left alone" "${out}" "widget=builtin"
}

test_session_export () {
  new_home
  : > "${LOG}"
  mkdir -p "${H}/.ussuri/logs"
  print -r -- "hello from the session" > "${H}/.ussuri/logs/terminal-test-1.log"
  # An ansifilter stub that copies its input file (-i FILE), so the test does not need the real tool
  sed "s#__LOG__#${LOG}#" > "${STUBS}/ansifilter" << 'EOF'
#!/bin/sh
echo "ansifilter $*" >> __LOG__
while [ $# -gt 0 ]; do case "$1" in -i) shift; cat "$1"; exit 0 ;; esac; shift; done
exit 1
EOF
  chmod +x "${STUBS}/ansifilter"
  env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERM_PROGRAM=Apple_Terminal TERMINAL_THEME= USSURI_SESSION_LOG="${H}/.ussuri/logs/terminal-test-1.log" \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1; ussuri-export > /dev/null 2>&1' zsh "${SCRIPT}" > /dev/null 2>&1
  check "ussuri-export writes the session's log to exports under the same name" "$( cat "${H}/.ussuri/exports/terminal-test-1.txt" 2> /dev/null )" "hello from the session"
  check "the export is only readable by you" "$( stat -c '%a' "${H}/.ussuri/exports/terminal-test-1.txt" 2> /dev/null || stat -f '%Lp' "${H}/.ussuri/exports/terminal-test-1.txt" )" "600"
  check "and its folder too" "$( stat -c '%a' "${H}/.ussuri/exports" 2> /dev/null || stat -f '%Lp' "${H}/.ussuri/exports" )" "700"
  rm -f "${STUBS}/ansifilter"
}

test_running_title () {
  # While a command runs the title is its name (not the script wrapper's), and the first word after any NAME=value is used
  new_home
  local out
  out=$( env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "${preexec_functions[(Ie)apply_running_title]}"
apply_running_title "make -j4" | od -c | head -1
apply_running_title "FOO=1 BAR=2 vim notes.txt" | od -c | head -1
apply_running_title "/usr/local/bin/git status" | od -c | head -1' zsh "${SCRIPT}" 2> /dev/null )
  check "a command's name is set as the title before it runs" "$( print -r -- "${out}" | grep -c 'm   a   k   e' )" "1"
  check "variable assignments before the command are skipped" "$( print -r -- "${out}" | grep -c 'v   i   m' )" "1"
  check "and a path gives its last part" "$( print -r -- "${out}" | grep -c 'g   i   t' )" "1"
  check "the hook is registered in an interactive login" "$( print -r -- "${out}" | head -1 | grep -c '^[1-9]' )" "1"
  out=$( env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERMINAL_TITLE=none \
    PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "[${preexec_functions[(r)apply_running_title]}]"' zsh "${SCRIPT}" 2> /dev/null | tail -1 )
  check "TERMINAL_TITLE=none leaves the title alone, so no hook" "${out}" "[]"
}

test_session_log_notice () {
  # The shell started under script says where the session is logged, once: a nested shell (no USSURI_SESSION_NEW) does not
  new_home
  local out log="${H}/.ussuri/logs/terminal-test-3.log"
  mkdir -p "${H}/.ussuri/logs"; : > "${log}"
  out=$( env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERM_PROGRAM=Apple_Terminal TERMINAL_THEME= USSURI_SESSION_LOG="${log}" USSURI_SESSION_NEW=true \
    PATH="${TEST_PATH_PREFIX}${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" 2>&1' zsh "${SCRIPT}" 2> /dev/null )
  check "a new logged session says where it is logged" "$( print -r -- "${out}" | grep -c "This session is logged to ${log} " )" "1"
  out=$( env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERM_PROGRAM=Apple_Terminal TERMINAL_THEME= USSURI_SESSION_LOG="${log}" \
    PATH="${TEST_PATH_PREFIX}${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" 2>&1' zsh "${SCRIPT}" 2> /dev/null )
  check "a shell without the new-session flag says nothing" "$( print -r -- "${out}" | grep -c "This session is logged" )" "0"
}

test_iterm_shell_integration () {
  new_home
  : > "${LOG}"
  # The installer the stub curl serves: it writes the integration file into $HOME and leaves a marker
  cat > "${TMP}/iterm-installer.sh" << 'EOF'
touch "$HOME/installer-ran"
printf 'ITERM_INTEGRATION_LOADED=yes\n' > "$HOME/.iterm2_shell_integration.zsh"
EOF
  stub curl "cat ${TMP}/iterm-installer.sh"
  # A login that prints whether the integration was sourced into the same shell (the script is sourced, not run)
  login () {
    env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERMINAL_LOGGING=false ITERM_LOGGING=false ITERM2_THEMES=false "$@" \
      PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1
print -r -- "[${ITERM_INTEGRATION_LOADED}]"' zsh "${SCRIPT}" 2> /dev/null | tail -1
  }
  check "off when set to false: nothing is installed or sourced" "$( login ITERM2_SHELL_INTEGRATION=false TERM_PROGRAM=iTerm.app )" "[]"
  check "and no installer runs" "$( [[ -e "${H}/installer-ran" ]] && print yes || print no )" "no"
  check "not in iTerm2: nothing happens" "$( login TERM_PROGRAM=Apple_Terminal TERMINAL_THEME= )" "[]"
  check "and no installer runs there" "$( [[ -e "${H}/installer-ran" ]] && print yes || print no )" "no"
  check "on by default in iTerm2: with no file, the installer runs and the file is sourced" "$( login TERM_PROGRAM=iTerm.app )" "[yes]"
  check "the installer ran once" "$( [[ -e "${H}/installer-ran" ]] && print yes || print no )" "yes"
  rm -f "${H}/installer-ran"
  check "with the file in place, it is sourced without running the installer again" "$( login ITERM2_SHELL_INTEGRATION=true TERM_PROGRAM=iTerm.app )" "[yes]"
  check "and the installer does not run" "$( [[ -e "${H}/installer-ran" ]] && print yes || print no )" "no"
  rm -f "${STUBS}/curl"
}

test_iterm_themes () {
  if ! (( $+commands[git] )); then
    print -r -- "  skip  git is not here"
    return
  fi
  new_home
  : > "${LOG}"
  # A local repository standing in for iTerm2-Color-Schemes, so nothing is fetched from the network
  local src="${TMP}/schemes-src" dest="${H}/.ussuri/iterm2-color-schemes" waited
  rm -rf "${src}"
  mkdir -p "${src}"
  print -r -- "<plist/>" > "${src}/Dracula.itermcolors"
  git -C "${src}" init -q
  git -C "${src}" add Dracula.itermcolors
  git -C "${src}" -c user.name=test -c user.email=test@example.invalid commit -q -m presets
  login () {
    env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERMINAL_LOGGING=false ITERM_LOGGING=false ITERM2_SHELL_INTEGRATION=false \
      ITERM2_THEMES_URL="file://${src}" "$@" \
      PATH="${TEST_PATH_PREFIX}${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1' zsh "${SCRIPT}" > /dev/null 2>&1
  }
  # Outside iTerm2 nothing is cloned
  login TERM_PROGRAM=Apple_Terminal TERMINAL_THEME=
  sleep 2
  check "outside iTerm2 nothing is cloned" "$( [[ -e "${dest}" ]] && print yes || print no )" "no"
  # In iTerm2 the clone runs in the background: wait for it, up to 30 seconds
  login TERM_PROGRAM=iTerm.app
  waited=0
  while [[ ! -d "${dest}" ]] && (( waited < 30 )); do sleep 1; waited=$(( waited + 1 )); done
  check "in iTerm2 the repository is cloned in the background" "$( [[ -f "${dest}/Dracula.itermcolors" ]] && print yes || print no )" "yes"
  check "and no partial folder is left" "$( [[ -e "${dest}.partial" ]] && print yes || print no )" "no"
  # Once it is there it is not cloned again: a file added to the clone is still there after a login
  print -r -- "keep" > "${dest}/keep.txt"
  login TERM_PROGRAM=iTerm.app
  sleep 2
  check "a login with the clone in place leaves it alone" "$( [[ -f "${dest}/keep.txt" ]] && print yes || print no )" "yes"
  rm -rf "${dest}"
  login TERM_PROGRAM=iTerm.app ITERM2_THEMES=false
  sleep 2
  check "ITERM2_THEMES=false clones nothing" "$( [[ -e "${dest}" ]] && print yes || print no )" "no"
  rm -rf "${src}"
}

test_iterm_theme () {
  if [[ ! -x /usr/libexec/PlistBuddy ]]; then
    print -r -- "  skip  PlistBuddy is not here (macOS only)"
    return
  fi
  new_home
  : > "${LOG}"
  # The default profile (G2, second) with its own colours and a key the theme does not have, plus another profile
  local fixture="${H}/iterm-fixture.plist" theme="${H}/.ussuri/iterm2-color-schemes/schemes/Tank.itermcolors" orig pb=/usr/libexec/PlistBuddy
  mkdir -p "${H}/.ussuri/iterm2-color-schemes/schemes"
  cat > "${fixture}" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Default Bookmark Guid</key><string>G2</string>
<key>New Bookmarks</key><array>
<dict><key>Guid</key><string>G1</string><key>Name</key><string>Other</string><key>Background Color</key><dict><key>Red Component</key><real>0.2</real></dict></dict>
<dict><key>Guid</key><string>G2</string><key>Name</key><string>Default</string><key>Keep Me</key><string>yes</string><key>Background Color</key><dict><key>Red Component</key><real>0.2</real></dict><key>Ansi 0 Color</key><dict><key>Red Component</key><real>0.0</real></dict></dict>
</array>
</dict></plist>
EOF
  # A theme with a new background and a new ANSI 0; the profile's Keep Me is not in it
  cat > "${theme}" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Background Color</key><dict><key>Red Component</key><real>0.9</real></dict>
<key>Ansi 0 Color</key><dict><key>Red Component</key><real>0.5</real></dict>
</dict></plist>
EOF
  orig=$(<"${STUBS}/defaults")
  sed "s#__LOG__#${LOG}#; s#__FIXTURE__#${fixture}#" > "${STUBS}/defaults" << 'EOF'
#!/bin/sh
echo "defaults $*" >> __LOG__
case "$1" in
  read) if [ "$3" = "Default Bookmark Guid" ]; then echo G2; exit 0; fi; exit 1 ;;
  export) cp __FIXTURE__ "$3"; exit 0 ;;
  import) cp "$3" __FIXTURE__; echo "imported" >> __LOG__; exit 0 ;;
  write) exit 0 ;;
esac
exit 1
EOF
  cat > "${STUBS}/pgrep" << 'EOF'
#!/bin/sh
[ -n "${FAKE_ITERM}" ] && exit 0
exit 1
EOF
  chmod +x "${STUBS}/pgrep"
  # open and osascript are stubs that log their calls, so nothing reaches the real iTerm2
  stub open "echo \"open \$*\" >> ${LOG}"
  stub osascript "echo \"osascript \$*\" >> ${LOG}; echo 1"
  login () {
    env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERMINAL_LOGGING=false ITERM_LOGGING=false ITERM2_THEMES=false ITERM2_SHELL_INTEGRATION=false ITERM2_THEME=Tank ITERM2_FONT= "$@" \
      PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1' zsh "${SCRIPT}" > /dev/null 2>&1
  }
  login
  check "Tank is set by default: the default profile's background is the theme's" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Background\\ Color:Red\\ Component" "${fixture}" 2> /dev/null )" "0.900000"
  check "and its ANSI 0 is replaced" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Ansi\\ 0\\ Color:Red\\ Component" "${fixture}" 2> /dev/null )" "0.500000"
  check "the dark and light variants get the theme too" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Background\\ Color\\ \\(Dark\\):Red\\ Component" "${fixture}" 2> /dev/null )$( "${pb}" -c "Print :New\\ Bookmarks:1:Background\\ Color\\ \\(Light\\):Red\\ Component" "${fixture}" 2> /dev/null )" "0.9000000.900000"
  check "a key the theme does not have is kept" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Keep\\ Me" "${fixture}" 2> /dev/null )" "yes"
  check "the other profile is left alone" "$( "${pb}" -c "Print :New\\ Bookmarks:0:Background\\ Color:Red\\ Component" "${fixture}" 2> /dev/null )" "0.200000"
  check "the colours are imported once" "$( grep -c '^imported' "${LOG}" )" "1"
  check "the original profile is kept" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Background\\ Color:Red\\ Component" "${H}/.ussuri/iterm2-before-theme.plist" 2> /dev/null )" "0.200000"
  login
  check "a login with the theme already set does not import again" "$( grep -c '^imported' "${LOG}" )" "1"
  # Colours changed by hand are kept: the stamp is per theme name, so the same name is not applied again
  "${pb}" -c "Set :New\\ Bookmarks:1:Background\\ Color:Red\\ Component 0.3" "${fixture}" > /dev/null 2>&1
  login
  check "and a hand change is kept" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Background\\ Color:Red\\ Component" "${fixture}" 2> /dev/null )" "0.300000"
  login ITERM2_THEME=
  check "an empty ITERM2_THEME leaves the colours alone" "$( grep -c '^imported' "${LOG}" )" "1"
  login ITERM2_THEME=Missing
  check "a theme that is not in the clone does nothing" "$( grep -c '^imported' "${LOG}" )" "1"
  login ITERM2_THEME=../Tank
  check "a name with a path in it is refused" "$( grep -c '^imported' "${LOG}" )" "1"
  rm -f "${H}/.ussuri/iterm-theme-Tank.stamp"
  login FAKE_ITERM=1 TERM_PROGRAM=iTerm.app
  check "with iTerm2 running nothing is changed" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Background\\ Color:Red\\ Component" "${fixture}" 2> /dev/null )" "0.300000"
  # With iTerm2 open the preset is imported and set on the open sessions by AppleScript, once, in the background
  # The background job from the login above has finished by now, so it cannot write into the fresh log or the stamps
  sleep 3
  rm -f "${H}/.ussuri/iterm-theme-live-Tank.stamp" "${H}/.ussuri/iterm-theme-Tank.stamp" "${H}/.ussuri/iterm-theme-imported-Tank.stamp"
  : > "${LOG}"
  login FAKE_ITERM=1 TERM_PROGRAM=iTerm.app
  local waited=0
  while [[ ! -f "${H}/.ussuri/iterm-theme-live-Tank.stamp" ]] && (( waited < 15 )); do sleep 1; waited=$(( waited + 1 )); done
  check "with iTerm2 open the preset is imported" "$( grep -c '^open .*Tank.itermcolors' "${LOG}" )" "1"
  check "and set on the open sessions with AppleScript" "$( grep -c 'set color preset of s to "Tank"' "${LOG}" )" "1"
  check "and the default profile is left for when iTerm2 is closed" "$( grep -c '^imported' "${LOG}" )" "0"
  login FAKE_ITERM=1 TERM_PROGRAM=iTerm.app
  sleep 3
  check "a login with iTerm2 open and the preset already set does not ask again" "$( grep -c '^osascript' "${LOG}" )" "1"
  check "and the default profile is still left for when iTerm2 is closed" "$( grep -c '^imported' "${LOG}" )" "0"
  rm -f "${STUBS}/open" "${STUBS}/osascript"
  # The preset is imported once, so a later run with the stamps cleared sets it without importing again
  rm -f "${H}/.ussuri/iterm-theme-live-Tank.stamp"
  login FAKE_ITERM=1 TERM_PROGRAM=iTerm.app
  sleep 3
  check "the preset is not imported a second time" "$( grep -c '^open ' "${LOG}" )" "1"
  # With no window open AppleScript sets nothing (it returns 0), so the stamp is not written and the next login tries again
  rm -f "${H}/.ussuri/iterm-theme-live-Tank.stamp"
  stub osascript "echo \"osascript \$*\" >> ${LOG}; echo 0"
  login FAKE_ITERM=1 TERM_PROGRAM=iTerm.app
  sleep 3
  check "with no window open, the preset is not marked as set" "$( [[ -f "${H}/.ussuri/iterm-theme-live-Tank.stamp" ]] && print yes || print no )" "no"
  # Once the default is written, opening iTerm2 still sets the open sessions
  stub osascript "echo \"osascript \$*\" >> ${LOG}; echo 1"
  rm -f "${H}/.ussuri/iterm-theme-live-Tank.stamp"
  stub osascript "echo \"osascript \$*\" >> ${LOG}; echo 1"
  : > "${LOG}"
  login FAKE_ITERM=1 TERM_PROGRAM=iTerm.app
  waited=0
  while [[ ! -f "${H}/.ussuri/iterm-theme-live-Tank.stamp" ]] && (( waited < 15 )); do sleep 1; waited=$(( waited + 1 )); done
  check "with the default already written, iTerm2 open still sets the open sessions" "$( grep -c '^osascript' "${LOG}" )" "1"
  rm -f "${STUBS}/osascript"
  check "and the next login outside iTerm2 sets it" "$( login; "${pb}" -c "Print :New\\ Bookmarks:1:Background\\ Color:Red\\ Component" "${fixture}" 2> /dev/null )" "0.900000"
  print -r -- "${orig}" > "${STUBS}/defaults"
  rm -f "${STUBS}/pgrep"
}

test_iterm_session_log_notice () {
  # An iTerm2 session says where iTerm2 logs it, found by the session's id in the log's name
  new_home
  local guid="F2E187E4-AB46-4656-A6F4-873AC0EC38D3" out other log="${H}/.ussuri/logs/iterm-20261205_135225.Default.w1t0p0.F2E187E4-AB46-4656-A6F4-873AC0EC38D3.48012.4179953402.log"
  mkdir -p "${H}/.ussuri/logs"; : > "${log}"
  # Both start with the same environment: the defaults stub answers no profile, so iTerm2 logging is not touched
  iterm_shell_login () {
    env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERM_PROGRAM=iTerm.app ITERM2_THEMES=false ITERM2_SHELL_INTEGRATION=false \
      TERMINAL_LOGGING=false "$@" \
      PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" 2>&1' zsh "${SCRIPT}" 2> /dev/null
  }
  out=$( iterm_shell_login ITERM_SESSION_ID=w1t0p0:${guid} )
  check "an iTerm2 session says where iTerm2 logs it" "$( print -r -- "${out}" | grep -c "logged by iTerm2 to ${log} " )" "1"
  out=$( iterm_shell_login ITERM_SESSION_ID=w1t0p0:${guid} USSURI_ITERM_LOG_NOTED=w1t0p0:${guid} )
  check "a nested shell in the same session says nothing" "$( print -r -- "${out}" | grep -c "logged by iTerm2" )" "0"
  out=$( iterm_shell_login ITERM_SESSION_ID=w2t0p0:AAAAAAAA-0000-0000-0000-000000000000 )
  check "a session with no log of its own says nothing" "$( print -r -- "${out}" | grep -c "logged by iTerm2" )" "0"
  out=$( iterm_shell_login ITERM_SESSION_ID=w1t0p0:${guid} ITERM_LOGGING=false )
  check "with ITERM_LOGGING=false it says nothing" "$( print -r -- "${out}" | grep -c "logged by iTerm2" )" "0"
  out=$( iterm_shell_login ITERM_SESSION_ID=w1t0p0:${guid} TERM_PROGRAM=Apple_Terminal TERMINAL_THEME= )
  check "outside iTerm2 it says nothing" "$( print -r -- "${out}" | grep -c "logged by iTerm2" )" "0"
}

test_terminal_theme () {
  if ! (( $+commands[git] )); then
    print -r -- "  skip  git is not here"
    return
  fi
  new_home
  : > "${LOG}"
  # A local repository standing in for macos-terminal-themes, so nothing is fetched from the network
  local src="${TMP}/terminal-themes-src" dest="${H}/.ussuri/macos-terminal-themes" waited
  rm -rf "${src}"
  mkdir -p "${src}/themes"
  print -r -- "<plist/>" > "${src}/themes/Chalk.terminal"
  git -C "${src}" init -q
  git -C "${src}" add themes
  git -C "${src}" -c user.name=test -c user.email=test@example.invalid commit -q -m themes
  # open and osascript are stubs that log their calls; osascript fails when FAKE_TERMINAL_FAIL is set
  stub open "echo \"open \$*\" >> ${LOG}"
  stub osascript "echo \"osascript \$*\" >> ${LOG}; [ -n \"\${FAKE_TERMINAL_FAIL}\" ] && exit 1; exit 0"
  login () {
    env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERM_PROGRAM=Apple_Terminal TERMINAL_LOGGING=false ITERM_LOGGING=false \
      ITERM2_THEMES=false ITERM2_SHELL_INTEGRATION=false ITERM2_THEME= TERMINAL_THEMES_URL="file://${src}" "$@" \
      PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1' zsh "${SCRIPT}" > /dev/null 2>&1
  }
  # The first login clones the repository in the background, and the theme waits for the next login
  login
  waited=0
  while [[ ! -d "${dest}" ]] && (( waited < 30 )); do sleep 1; waited=$(( waited + 1 )); done
  check "in Terminal.app the themes repository is cloned in the background" "$( [[ -f "${dest}/themes/Chalk.terminal" ]] && print yes || print no )" "yes"
  check "and no partial folder is left" "$( [[ -e "${dest}.partial" ]] && print yes || print no )" "no"
  check "the clone is not used until the next login" "$( grep -c 'set default settings' "${LOG}" )" "0"
  # The next login imports Chalk once and makes it the default for new windows
  login
  waited=0
  while [[ ! -f "${H}/.ussuri/terminal-theme-Chalk.stamp" ]] && (( waited < 15 )); do sleep 1; waited=$(( waited + 1 )); done
  check "Chalk is imported once" "$( grep -c '^open .*themes/Chalk.terminal' "${LOG}" )" "1"
  check "and made the default settings set" "$( grep -c 'set default settings' "${LOG}" )" "1"
  check "the name is passed to AppleScript" "$( grep -c 'Chalk$' "${LOG}" )" "1"
  login
  sleep 3
  check "a login with the theme set does not import or set it again" "$( grep -c '^open ' "${LOG}" ):$( grep -c 'set default settings' "${LOG}" )" "1:1"
  # A failed AppleScript leaves the theme unmarked, so the next login tries again
  rm -f "${H}/.ussuri/terminal-theme-Chalk.stamp"
  login FAKE_TERMINAL_FAIL=1
  sleep 3
  check "a failed AppleScript is not marked as done" "$( [[ -f "${H}/.ussuri/terminal-theme-Chalk.stamp" ]] && print yes || print no )" "no"
  # An empty TERMINAL_THEME turns it off, clone included
  rm -rf "${dest}"
  : > "${LOG}"
  login TERMINAL_THEME=
  sleep 3
  check "an empty TERMINAL_THEME does nothing and clones nothing" "$( [[ -e "${dest}" ]] && print yes || print no ):$( grep -c 'set default settings' "${LOG}" )" "no:0"
  rm -f "${STUBS}/open" "${STUBS}/osascript"
  rm -rf "${src}"
}

test_iterm_font () {
  if [[ ! -x /usr/libexec/PlistBuddy ]]; then
    print -r -- "  skip  PlistBuddy is not here (macOS only)"
    return
  fi
  new_home
  : > "${LOG}"
  local fixture="${H}/iterm-fixture.plist" orig pb=/usr/libexec/PlistBuddy
  cat > "${fixture}" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Default Bookmark Guid</key><string>G2</string>
<key>New Bookmarks</key><array>
<dict><key>Guid</key><string>G1</string><key>Name</key><string>Other</string><key>Normal Font</key><string>Monaco 12</string></dict>
<dict><key>Guid</key><string>G2</string><key>Name</key><string>Default</string><key>Normal Font</key><string>Monaco 12</string></dict>
</array>
</dict></plist>
EOF
  orig=$(<"${STUBS}/defaults")
  sed "s#__LOG__#${LOG}#; s#__FIXTURE__#${fixture}#" > "${STUBS}/defaults" << 'EOF'
#!/bin/sh
echo "defaults $*" >> __LOG__
case "$1" in
  read) if [ "$3" = "Default Bookmark Guid" ]; then echo G2; exit 0; fi; exit 1 ;;
  export) cp __FIXTURE__ "$3"; exit 0 ;;
  import) cp "$3" __FIXTURE__; echo "imported" >> __LOG__; exit 0 ;;
  write) exit 0 ;;
esac
exit 1
EOF
  cat > "${STUBS}/pgrep" << 'EOF'
#!/bin/sh
[ -n "${FAKE_ITERM}" ] && exit 0
exit 1
EOF
  chmod +x "${STUBS}/pgrep"
  login () {
    env -i HOME="${H}" USER=tester LOGNAME=tester TERM=xterm TERMINAL_LOGGING=false ITERM_LOGGING=false ITERM2_THEMES=false \
      ITERM2_SHELL_INTEGRATION=false ITERM2_THEME= "$@" \
      PATH="${TEST_PATH_PREFIX}${STUBS}:${H}/.rbenv/bin:${H}/.pyenv/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
      "${TEST_OS_ENV[@]}" "${EXTRA_ENV[@]}" zsh -i -c 'src="$1"; shift; source "${src}" > /dev/null 2>&1' zsh "${SCRIPT}" > /dev/null 2>&1
  }
  login
  check "the default profile's Normal Font is the default" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Normal\\ Font" "${fixture}" 2> /dev/null )" "FiraCodeNF-Reg 12"
  check "the other profile keeps its font" "$( "${pb}" -c "Print :New\\ Bookmarks:0:Normal\\ Font" "${fixture}" 2> /dev/null )" "Monaco 12"
  check "the original is kept" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Normal\\ Font" "${H}/.ussuri/iterm2-before-font.plist" 2> /dev/null )" "Monaco 12"
  check "imported once" "$( grep -c '^imported' "${LOG}" )" "1"
  login
  check "a login with the font set does not import again" "$( grep -c '^imported' "${LOG}" )" "1"
  rm -f "${H}/.ussuri/iterm-font-"*.stamp
  login FAKE_ITERM=1
  check "with iTerm2 running the font is not changed" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Normal\\ Font" "${fixture}" 2> /dev/null )" "FiraCodeNF-Reg 12"
  "${pb}" -c "Set :New\\ Bookmarks:1:Normal\\ Font Monaco\\ 12" "${fixture}" > /dev/null 2>&1
  login ITERM2_FONT=
  check "an empty ITERM2_FONT leaves the font alone" "$( grep -c '^imported' "${LOG}" )" "1"
  login ITERM2_FONT="Menlo 14"
  check "a different value is set" "$( "${pb}" -c "Print :New\\ Bookmarks:1:Normal\\ Font" "${fixture}" 2> /dev/null )" "Menlo 14"
  print -r -- "${orig}" > "${STUBS}/defaults"
  rm -f "${STUBS}/pgrep"
}

# Run

make_stubs
FILTER="$1"
for name in ${(ok)functions[(I)test_*]}; do
  [[ -n "${FILTER}" && "${name}" != *"${FILTER}"* ]] && continue
  remove_linux_stubs
  print -r -- "${name#test_}"
  ${name}
done
print
print -r -- "${PASS} passed, ${FAIL} failed"
(( FAIL == 0 ))
