#!/usr/bin/env zsh
#
# Check that the newest version is the next one after the release before it, as CLAUDE.md's numbering rules say:
# the last part goes up by one, and when it would pass 9 it goes back to 0 and the part before it goes up by one.
# So 2.5.2 -> 2.5.3, 2.5.9 -> 2.6.0 and 2.9.9 -> 3.0.0. A bump such as 2.5.2 -> 2.6.0 fails.
#
# It compares the newest CHANGELOG.md entry with the entry before it (the one that was released last), and checks
# that the script header and README.md Current Version show the newest one. Older history is not checked: it has
# a minor bump that was not a rollover (2.4.1 -> 2.5.0), and this check is for the bump being made now.
#
# Usage: zsh tests/version-increment.zsh [-v]
# Exit status: 0 if every check passes, 1 if not

ROOT="${0:A:h:h}"
VERBOSE=0
[[ "$1" == "-v" ]] && VERBOSE=1
FAIL=0
PASS=0

fail () {
  print -r -- "FAIL  $*"
  FAIL=$(( FAIL + 1 ))
}

pass () {
  PASS=$(( PASS + 1 ))
  (( VERBOSE )) && print -r -- "ok    $*"
  return 0
}

# A version is valid when it is X.Y.Z with each part a single digit
valid_version () {
  [[ "$1" =~ '^[0-9]\.[0-9]\.[0-9]$' ]]
}

# The version that follows the one given: the last part plus one, carried into the parts before it when it passes 9.
# Prints nothing and fails for a version that has no successor under the single digit rule (9.9.9)
next_version () {
  local x="${1%%.*}" rest="${1#*.}" y z
  y="${rest%%.*}"
  z="${rest#*.}"
  if (( z < 9 )); then
    z=$(( z + 1 ))
  elif (( y < 9 )); then
    y=$(( y + 1 )); z=0
  elif (( x < 9 )); then
    x=$(( x + 1 )); y=0; z=0
  else
    return 1
  fi
  print -r -- "${x}.${y}.${z}"
}

# Self-check: the successor rule itself is right, so the checks below mean something
for pair in 2.5.2:2.5.3 2.5.8:2.5.9 2.5.9:2.6.0 1.0.9:1.1.0 1.9.9:2.0.0 2.9.9:3.0.0 0.0.0:0.0.1; do
  from="${pair%%:*}"
  want="${pair#*:}"
  got=$( next_version "${from}" )
  [[ "${got}" == "${want}" ]] && pass "self-check: ${from} is followed by ${want}" || fail "self-check: ${from} should be followed by ${want}, got '${got}'"
done
next_version 9.9.9 > /dev/null && fail "self-check: 9.9.9 should have no successor" || pass "self-check: 9.9.9 has no successor under single digits"

# The versions in the changelog, newest first, skipping any Unreleased heading
typeset -a versions
for h in ${(f)"$( grep -E '^## \[' "${ROOT}/CHANGELOG.md" )"}; do
  [[ "${h}" =~ '^## \[([^]]+)\]' ]] || continue
  [[ "${match[1]}" == "Unreleased" ]] && continue
  versions+=( "${match[1]}" )
done
if (( ${#versions} < 2 )); then
  fail "CHANGELOG.md needs at least two versions to check an increment, it has ${#versions}"
  print
  print -r -- "${PASS} passed, ${FAIL} failed"
  exit 1
fi
newest="${versions[1]}"
previous="${versions[2]}"
valid_version "${newest}" && valid_version "${previous}" || {
  fail "CHANGELOG.md newest versions '${newest}' and '${previous}' are not X.Y.Z with single digits"
  print
  print -r -- "${PASS} passed, ${FAIL} failed"
  exit 1
}

# The increment: the newest version must be the successor of the one before it
expected=$( next_version "${previous}" )
if [[ "${newest}" == "${expected}" ]]; then
  pass "${newest} follows ${previous}: ${expected} is the next version"
else
  fail "${newest} does not follow ${previous}: the next version after ${previous} is ${expected}, so the bump is not incremented correctly"
fi

# The script header and README.md must show the same newest version, so the bump is complete
header=$( awk '/^# Version: /{ print $3; exit }' "${ROOT}/ussuri.zsh" )
readme=$( grep -m1 '^Current Version: ' "${ROOT}/README.md" | sed 's/^Current Version: //' )
[[ "${header}" == "${newest}" ]] && pass "ussuri.zsh header is ${newest}" || fail "ussuri.zsh header is '${header}', the newest CHANGELOG.md entry is ${newest}"
[[ "${readme}" == "${newest}" ]] && pass "README.md Current Version is ${newest}" || fail "README.md Current Version is '${readme}', the newest CHANGELOG.md entry is ${newest}"

print
print -r -- "${PASS} passed, ${FAIL} failed"
(( FAIL == 0 ))
