#!/usr/bin/env bash
# Exercises the two uninstall scripts in Casks/freefirewall.rb without touching
# the real system. Every system path the scripts use (systemextensionsctl,
# launchctl, pfctl, the pf anchor, the Insights folder) is rewritten to a fake
# inside a throwaway folder, so nothing outside that folder can change.
#
# It checks that:
#   - `brew upgrade`, `brew reinstall` and `brew install` skip both scripts,
#     also with a global flag before the command (`brew --debug upgrade`),
#   - `brew uninstall` quits a running FreeFirewall, then asks FreeFirewall to
#     remove a still active network extension and goes on once it is gone; it refuses with one short line
#     when that did not work, when the app is too old to be asked, and when the
#     listing itself fails, and prints the reason FreeFirewall got from macOS
#     in one line when it wrote one (#396); an extension macOS already stopped ("terminated
#     waiting to uninstall on reboot") does not hold it up,
#   - `brew uninstall` stops the helper, empties the anchor file without
#     deleting it, flushes the anchor and removes Insights,
#   - it refuses while the helper still runs from the bundle, when the anchor
#     is a symlink, and when pfctl fails,
#   - a run whose brew command cannot be found refuses and touches nothing,
#   - a sudo-like layer between brew and the script never decides the brew
#     command (only the Ruby process does),
#   - the cask hands both scripts to `/bin/sh -s` on standard input, so the
#     command Homebrew prints when one fails holds no script text.
#
# Not covered here: the real sudo prompt and the real systemextensionsctl,
# launchctl, pfctl, open, pkill and PlistBuddy. Those need a real `brew uninstall`
# on a Mac.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CASK="$ROOT/Casks/freefirewall.rb"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/freesnitch-cask-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }

# Pull the two heredocs out of the cask, in order: early_script, then script.
# Ruby reads them, as Homebrew does, so backslash escapes in the cask reach the
# scripts the way they really run. #{appdir} stays as text for the rewrite below.
extract() {
  ruby -e '
    blocks = File.read(ARGV[0]).scan(/<<~SH,\n(.*?)^ *SH$/m)
    appdir = "\#{appdir}"
    print eval("<<~SH\n" + blocks[ARGV[1].to_i - 1][0] + "SH\n", binding)
  ' "$CASK" "$1"
}

GUARD_SRC="$TMP/guard.sh"
TEARDOWN_SRC="$TMP/teardown.sh"
extract 1 > "$GUARD_SRC"
extract 2 > "$TEARDOWN_SRC"
[[ -s "$GUARD_SRC" && -s "$TEARDOWN_SRC" ]] || { echo "could not extract both scripts from $CASK"; exit 1; }

# Fresh fake system for one case.
setup() {
  SYS="$TMP/case-$1"
  rm -rf "$SYS"
  mkdir -p "$SYS/bin" "$SYS/etc/pf.anchors" "$SYS/support/Insights"
  : > "$SYS/calls"
  echo "pass out quick on en0 all" > "$SYS/etc/pf.anchors/puresnitch"
  touch "$SYS/support/Insights/day.json"

  cat > "$SYS/bin/systemextensionsctl" <<EOF
#!/bin/sh
echo "systemextensionsctl \$*" >> "$SYS/calls"
[ -f "$SYS/sysext-fails" ] && exit 1
echo "1 extension(s)"
[ -f "$SYS/sysext-present" ] && echo "*	*	BHAF4L4726	io.isaaclins.freesnitch.netext (1.1.0/34)	FreeFirewall	[activated enabled]"
[ -f "$SYS/sysext-validating" ] && echo "*	*	BHAF4L4726	io.isaaclins.freesnitch.netext (1.1.0/34)	FreeFirewall	[validating by category]"
[ -f "$SYS/sysext-disabled" ] && echo "		BHAF4L4726	io.isaaclins.freesnitch.netext (1.1.0/34)	FreeFirewall	[activated disabled]"
[ -f "$SYS/sysext-stopped" ] && echo "		BHAF4L4726	io.isaaclins.freesnitch.netext (1.1.0/34)	FreeFirewall	[terminated waiting to uninstall on reboot]"
exit 0
EOF
  # The app answers --remove-network-extension only from 1.2.0 on.
  mkdir -p "$SYS/Applications/FreeFirewall.app/Contents"
  echo "plist" > "$SYS/Applications/FreeFirewall.app/Contents/Info.plist"
  cat > "$SYS/bin/PlistBuddy" <<EOF
#!/bin/sh
echo "PlistBuddy \$*" >> "$SYS/calls"
[ -f "$SYS/app-new" ] && [ -f "\$3" ] && exit 0
echo "Print: Entry Does Not Exist" >&2
exit 1
EOF
  cat > "$SYS/bin/pkill" <<EOF
#!/bin/sh
echo "pkill \$*" >> "$SYS/calls"
[ -f "$SYS/app-hangs" ] || rm -f "$SYS/app-running"
exit 0
EOF
  cat > "$SYS/bin/pgrep" <<EOF
#!/bin/sh
[ -f "$SYS/app-running" ]
EOF
  cat > "$SYS/bin/sleep" <<EOF
#!/bin/sh
exit 0
EOF
  cat > "$SYS/bin/open" <<EOF
#!/bin/sh
echo "open \$*" >> "$SYS/calls"
# The removal only counts when no other FreeFirewall was still running.
[ -f "$SYS/app-running" ] && { echo "open while running" >> "$SYS/calls"; exit 0; }
if [ -f "$SYS/app-removes" ]; then rm -f "$SYS/sysext-present"; touch "$SYS/sysext-stopped"; fi
# A FreeFirewall that could not remove it writes macOS's reason into the file
# after --removal-report, as the app does (#396).
report=
while [ "\$#" -gt 0 ]; do
  [ "\$1" = --removal-report ] && { report="\$2"; echo "\$2" > "$SYS/report-path"; }
  shift
done
if [ -f "$SYS/app-reason" ] && [ -n "\$report" ]; then cat "$SYS/app-reason" > "\$report"; fi
# The uninstall is interrupted while it waits for FreeFirewall.
if [ -f "$SYS/interrupted" ]; then kill -"\$(cat "$SYS/interrupted")" "\$PPID"; exit 0; fi
exit 0
EOF
  cat > "$SYS/bin/launchctl" <<EOF
#!/bin/sh
echo "launchctl \$*" >> "$SYS/calls"
if [ "\$1" = print ]; then
  [ -f "$SYS/helper-stuck" ] && echo "program = /Applications/FreeFirewall.app/Contents/MacOS/FreeSnitchHelper"
  [ -f "$SYS/helper-stuck-old-name" ] && echo "program = /Applications/FreeSnitch.app/Contents/MacOS/FreeSnitchHelper"
fi
exit 0
EOF
  cat > "$SYS/bin/pfctl" <<EOF
#!/bin/sh
echo "pfctl \$*" >> "$SYS/calls"
[ -f "$SYS/pfctl-fails" ] && exit 1
exit 0
EOF
  chmod +x "$SYS/bin/"*

  sed -e "s#/usr/bin/systemextensionsctl#$SYS/bin/systemextensionsctl#g" \
      -e "s#/usr/libexec/PlistBuddy#$SYS/bin/PlistBuddy#g" \
      -e "s#/usr/bin/open#$SYS/bin/open#g" \
      -e "s#/usr/bin/pkill#$SYS/bin/pkill#g" \
      -e "s#/usr/bin/pgrep#$SYS/bin/pgrep#g" \
      -e "s#/bin/sleep#$SYS/bin/sleep#g" \
      -e "s|#{appdir}|$SYS/Applications|g" \
      "$GUARD_SRC" > "$SYS/guard.sh"
  sed -e "s#/bin/launchctl#$SYS/bin/launchctl#g" \
      -e "s#/sbin/pfctl#$SYS/bin/pfctl#g" \
      -e "s#/etc/pf.anchors/puresnitch#$SYS/etc/pf.anchors/puresnitch#g" \
      -e "s#/Library/Application Support/FreeSnitch/Insights#$SYS/support/Insights#g" \
      "$TEARDOWN_SRC" > "$SYS/teardown.sh"
  # The fakes must be the only thing the scripts can reach.
  if grep -Eq '(^|[^A-Za-z/])/(etc/pf|sbin/pfctl|bin/launchctl|usr/bin/systemextensionsctl|usr/bin/open|usr/bin/pkill|usr/bin/pgrep|bin/sleep|usr/libexec|Library/Application|Applications/FreeFirewall|Applications/FreeSnitch)' \
       <(sed -e "s#$SYS#FAKE#g" "$SYS/teardown.sh" "$SYS/guard.sh" | grep -v '^ *#' | grep -v 'echo "'); then
    echo "a real system path survived the rewrite"; exit 1
  fi
}

# Run a script the way brew does. brew is a Ruby process whose command line is
# `ruby ... /Library/Homebrew/brew.rb <command> ...`; a shell reached through a
# link named "ruby" stands in for it. Between brew and the script sits a layer
# like `sudo -E --`, and the script reaches `/bin/sh -s` on standard input, the
# way the cask hands it over.
run_as_brew() {
  local script="${@: -1}"
  # A long prefix keeps "brew.rb" far past column 80, where ps would cut a
  # command line it prints without a terminal and without -ww.
  local fake_brew="$TMP/prefix/a-long-folder-name-that-pushes-the-brew-command-past-eighty-columns/Library/Homebrew/brew.rb"
  mkdir -p "$(dirname "$fake_brew")" "$TMP/ruby-bin"
  ln -sf /bin/sh "$TMP/ruby-bin/ruby"
  printf '#!/bin/sh\n"$@"\nexit $?\n' > "$TMP/ruby-bin/sudo-layer"
  chmod +x "$TMP/ruby-bin/sudo-layer"
  printf '#!/bin/sh\n"%s" /bin/sh -s < "$SCRIPT"\nexit $?\n' "$TMP/ruby-bin/sudo-layer" > "$fake_brew"
  SCRIPT="$script" COLUMNS= "$TMP/ruby-bin/ruby" "$fake_brew" "${@:1:$#-1}" --cask freefirewall
}

expect_status() {
  local want="$1" name="$2"; shift 2
  local got=0
  "$@" > "$SYS/out" 2>&1 || got=$?
  if { [[ "$want" == 0 ]] && [[ "$got" == 0 ]]; } || { [[ "$want" != 0 ]] && [[ "$got" != 0 ]]; }; then
    pass "$name"
  else
    fail "$name (exit $got)"; sed 's/^/     /' "$SYS/out"
  fi
}

anchor_untouched() { [[ "$(cat "$SYS/etc/pf.anchors/puresnitch")" == "pass out quick on en0 all" ]]; }

for command in upgrade reinstall install; do
  setup "$command"
  touch "$SYS/sysext-present"
  expect_status 0 "brew $command skips the extension check" run_as_brew "$command" "$SYS/guard.sh"
  expect_status 0 "brew $command skips the teardown" run_as_brew "$command" "$SYS/teardown.sh"
  if [[ ! -s "$SYS/calls" ]] && anchor_untouched && [[ -e "$SYS/support/Insights/day.json" ]]; then
    pass "brew $command touches nothing"
  else
    fail "brew $command touches nothing"; cat "$SYS/calls"
  fi
done

setup flag-first
touch "$SYS/sysext-present"
expect_status 0 "brew --debug upgrade still counts as an upgrade" run_as_brew --debug upgrade "$SYS/guard.sh"
expect_status 1 "brew --verbose uninstall still counts as an uninstall" run_as_brew --verbose uninstall "$SYS/guard.sh"

setup sysext-present
touch "$SYS/sysext-present" "$SYS/app-new" "$SYS/app-removes"
expect_status 0 "uninstall has FreeFirewall remove an active extension, then goes on" run_as_brew uninstall "$SYS/guard.sh"
grep -q "^open -n -W $SYS/Applications/FreeFirewall.app --args --remove-network-extension" "$SYS/calls" \
  && pass "FreeFirewall is asked to remove its extension" || fail "FreeFirewall is asked to remove its extension"

# A copy updated in place by its own updater is still called FreeSnitch.app
# (the app renamed it only outside Homebrew): that one is asked.
setup old-name
mv "$SYS/Applications/FreeFirewall.app" "$SYS/Applications/FreeSnitch.app"
touch "$SYS/sysext-present" "$SYS/app-new" "$SYS/app-removes"
expect_status 0 "uninstall has a copy still called FreeSnitch.app remove its extension" run_as_brew uninstall "$SYS/guard.sh"
grep -q "^open -n -W $SYS/Applications/FreeSnitch.app --args --remove-network-extension" "$SYS/calls" \
  && pass "the copy under the old name is asked to remove its extension" || fail "the copy under the old name is asked to remove its extension"

# A running FreeFirewall quits before the removal is asked for, so it cannot
# undo it (#397).
setup app-running
touch "$SYS/sysext-present" "$SYS/app-new" "$SYS/app-removes" "$SYS/app-running"
expect_status 0 "a running FreeFirewall is quit before the removal is asked for" run_as_brew uninstall "$SYS/guard.sh"
if grep -q "^pkill -x FreeFirewall" "$SYS/calls" && grep -q "^pkill -x FreeSnitch" "$SYS/calls" \
   && ! grep -q "open while running" "$SYS/calls" \
   && [[ "$(grep -n '^pkill' "$SYS/calls" | tail -1 | cut -d: -f1)" -lt "$(grep -n '^open' "$SYS/calls" | cut -d: -f1)" ]]; then
  pass "the running copy, under either name, is gone before the second one starts"
else
  fail "the running copy, under either name, is gone before the second one starts"; cat "$SYS/calls"
fi

setup app-hangs
touch "$SYS/sysext-present" "$SYS/app-new" "$SYS/app-removes" "$SYS/app-running" "$SYS/app-hangs"
expect_status 1 "uninstall refuses when the running FreeFirewall does not quit" run_as_brew uninstall "$SYS/guard.sh"
grep -q "^open" "$SYS/calls" && fail "removal was asked for with FreeFirewall still running" || pass "no removal is asked for while it still runs"

setup app-could-not
touch "$SYS/sysext-present" "$SYS/app-new"
expect_status 1 "uninstall refuses when FreeFirewall could not remove the extension" run_as_brew uninstall "$SYS/guard.sh"
grep -q "Settings > Uninstall" "$SYS/out" && pass "the refusal says what to do" || fail "the refusal says what to do"
grep -q "systemextensionsctl\|replacing\|esac" "$SYS/out" && fail "the refusal prints script text" || pass "the refusal prints no script text"
grep -q "could not remove its network filter:" "$SYS/out" && fail "an empty reason is printed" || pass "no reason line when FreeFirewall gave none"
[[ -s "$SYS/report-path" && ! -e "$(cat "$SYS/report-path")" ]] && pass "the reason file is removed" || fail "the reason file is removed"

# The reason FreeFirewall got from macOS reaches the terminal in one line (#396).
setup app-reason
touch "$SYS/sysext-present" "$SYS/app-new"
printf 'The operation couldn\xe2\x80\x99t be completed. (OSSystemExtensionErrorDomain error 4.)\n\033[31mx\n' > "$SYS/app-reason"
expect_status 1 "uninstall refuses when FreeFirewall reports why it could not" run_as_brew uninstall "$SYS/guard.sh"
line=$(grep "could not remove its network filter:" "$SYS/out" || true)
[[ "$line" == "FreeFirewall could not remove its network filter: The operation couldn’t be completed. (OSSystemExtensionErrorDomain error 4.)[31mx" ]] \
  && pass "macOS's reason is printed in one line without control characters" || { fail "macOS's reason is printed in one line without control characters"; cat "$SYS/out"; }
grep -q "Settings > Uninstall" "$SYS/out" && pass "the reason comes with what to do" || fail "the reason comes with what to do"
grep -q "systemextensionsctl\|replacing\|esac\|report=" "$SYS/out" && fail "the reason line prints script text" || pass "the reason line prints no script text"
[[ ! -e "$(cat "$SYS/report-path")" ]] && pass "the reason file is removed after it was read" || fail "the reason file is removed after it was read"

# Interrupted while it waits for FreeFirewall: the reason file does not stay behind.
for signal in INT TERM HUP; do
  setup "interrupted-$signal"
  touch "$SYS/sysext-present" "$SYS/app-new"
  echo "$signal" > "$SYS/interrupted"
  expect_status 1 "an uninstall interrupted with $signal stops" run_as_brew uninstall "$SYS/guard.sh"
  [[ -s "$SYS/report-path" && ! -e "$(cat "$SYS/report-path")" ]] \
    && pass "the reason file is removed after $signal" || fail "the reason file is removed after $signal"
done

# A literal backslash sequence in the reason stays text: it must not turn
# into a line break or an escape character when it is printed.
setup app-reason-backslash
touch "$SYS/sysext-present" "$SYS/app-new"
printf '%s\n' 'first\nsecond \033[31mred \c tail' > "$SYS/app-reason"
expect_status 1 "uninstall refuses when the reason holds backslashes" run_as_brew uninstall "$SYS/guard.sh"
line=$(grep "could not remove its network filter:" "$SYS/out" || true)
[[ "$line" == 'FreeFirewall could not remove its network filter: first\nsecond \033[31mred \c tail' ]] \
  && pass "backslashes in the reason are printed as they are, in one line" || { fail "backslashes in the reason are printed as they are, in one line"; cat -v "$SYS/out"; }
grep -q "^second" "$SYS/out" && fail "the reason was split into two lines" || pass "the reason is not split"

setup app-too-old
touch "$SYS/sysext-present"
expect_status 1 "uninstall refuses for a FreeFirewall that cannot be asked" run_as_brew uninstall "$SYS/guard.sh"
grep -q "^open" "$SYS/calls" && fail "an older FreeFirewall was started" || pass "an older FreeFirewall is not started"

setup sysext-validating
touch "$SYS/sysext-validating"
expect_status 1 "an extension in any other state still holds the uninstall up" run_as_brew uninstall "$SYS/guard.sh"

setup sysext-disabled
touch "$SYS/sysext-disabled" "$SYS/app-new"
expect_status 0 "a disabled extension does not hold the uninstall up, as in the app" run_as_brew uninstall "$SYS/guard.sh"

setup sysext-stopped
touch "$SYS/sysext-stopped" "$SYS/app-new"
expect_status 0 "an extension macOS already stopped does not hold the uninstall up" run_as_brew uninstall "$SYS/guard.sh"
grep -q "^open" "$SYS/calls" && fail "FreeFirewall was started for a stopped extension" || pass "FreeFirewall is not started for a stopped extension"

setup sysext-fails
touch "$SYS/sysext-fails"
expect_status 1 "uninstall refuses when the extension list cannot be read" run_as_brew uninstall "$SYS/guard.sh"

# Not knowing the brew command must never tear anything down: an upgrade read
# as an uninstall would remove the firewall. Both scripts refuse instead, also
# with nothing left in the way of an uninstall.
setup unknown-command
expect_status 1 "the extension check refuses when the brew command is unknown" /bin/sh "$SYS/guard.sh"
grep -q "Could not tell" "$SYS/out" && pass "that refusal says why" || fail "that refusal says why"
expect_status 1 "the teardown refuses when the brew command is unknown" /bin/sh "$SYS/teardown.sh"
if [[ ! -s "$SYS/calls" ]] && anchor_untouched && [[ -e "$SYS/support/Insights/day.json" ]]; then
  pass "an unknown brew command touches nothing"
else
  fail "an unknown brew command touches nothing"; cat "$SYS/calls"
fi

setup clean
expect_status 0 "uninstall passes the extension check once it is gone" run_as_brew uninstall "$SYS/guard.sh"
expect_status 0 "uninstall teardown succeeds" run_as_brew uninstall "$SYS/teardown.sh"
grep -q "launchctl bootout system/io.isaaclins.freesnitch.helper" "$SYS/calls" && pass "the helper is stopped" || fail "the helper is stopped"
grep -q "pfctl -a puresnitch -F all" "$SYS/calls" && grep -q "pfctl -a puresnitch -f /dev/null" "$SYS/calls" \
  && pass "only the puresnitch anchor is flushed" || fail "only the puresnitch anchor is flushed"
grep -Eq "pfctl -(d|f /etc/pf.conf)" "$SYS/calls" && fail "pf itself was touched" || pass "pf itself is left alone"
if [[ -f "$SYS/etc/pf.anchors/puresnitch" ]] && ! grep -qv '^#' "$SYS/etc/pf.anchors/puresnitch"; then
  pass "the anchor file is kept and holds no rules"
else
  fail "the anchor file is kept and holds no rules"
fi
[[ ! -e "$SYS/support/Insights" ]] && pass "Insights is removed" || fail "Insights is removed"

setup helper-stuck
touch "$SYS/helper-stuck"
expect_status 1 "uninstall refuses while the helper still runs from the bundle" run_as_brew uninstall "$SYS/teardown.sh"
anchor_untouched && pass "nothing is flushed after that refusal" || fail "nothing is flushed after that refusal"

setup helper-stuck-old-name
touch "$SYS/helper-stuck-old-name"
expect_status 1 "uninstall refuses while the helper still runs from FreeSnitch.app" run_as_brew uninstall "$SYS/teardown.sh"
anchor_untouched && pass "nothing is flushed while it runs from the old name" || fail "nothing is flushed while it runs from the old name"

setup anchor-symlink
rm "$SYS/etc/pf.anchors/puresnitch"
echo "keep me" > "$SYS/elsewhere"
ln -s "$SYS/elsewhere" "$SYS/etc/pf.anchors/puresnitch"
expect_status 1 "uninstall refuses to write through a symlinked anchor" run_as_brew uninstall "$SYS/teardown.sh"
[[ "$(cat "$SYS/elsewhere")" == "keep me" ]] && pass "the symlink target is untouched" || fail "the symlink target is untouched"

setup pfctl-fails
touch "$SYS/pfctl-fails"
expect_status 1 "uninstall fails when the anchor cannot be flushed" run_as_brew uninstall "$SYS/teardown.sh"

setup no-anchor
rm "$SYS/etc/pf.anchors/puresnitch"
expect_status 0 "uninstall works when the anchor file was never created" run_as_brew uninstall "$SYS/teardown.sh"
[[ ! -e "$SYS/etc/pf.anchors/puresnitch" ]] && pass "no anchor file is created" || fail "no anchor file is created"

# What Homebrew prints on a failure is the command it ran: the executable and
# args, never the input. Read both script directives the way Homebrew does and
# check the script text is only in the input.
if ruby -e '
  src = File.read(ARGV[0])
  blocks = src.scan(/executable: "([^"]+)",\n\s*args:\s*(\[[^\]]*\]),\n\s*input:\s*<<~SH,/)
  exit 1 unless blocks.size == 2
  blocks.each { |exe, args| exit 1 unless exe == "/bin/sh" && eval(args) == ["-s"] }
  exit 1 if src.include?("args:       [\"-c\"")
' "$CASK"; then
  pass "both scripts reach /bin/sh -s on standard input, so a failure prints no script text"
else
  fail "both scripts reach /bin/sh -s on standard input, so a failure prints no script text"
fi

if (( failures > 0 )); then
  printf '\n%d check(s) failed.\n' "$failures"
  exit 1
fi
printf '\nAll checks passed.\n'
