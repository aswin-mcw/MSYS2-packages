#!/bin/bash
# Native ARM64 checks for dash and rebase.
pass=0; fail=0
ok() { echo "PASS: $1"; pass=$((pass+1)); }
ko() { echo "FAIL: $1"; fail=$((fail+1)); }
B=/usr/bin
t=$(mktemp -d)

# dash
[ "$($B/dash -c 'echo hello')" = hello ] && ok "dash -c echo" || ko "dash -c echo"
[ "$($B/dash -c 'x=3; y=4; echo $((x*y))')" = 12 ] && ok "dash arithmetic" || ko "dash arithmetic"
[ "$($B/dash -c 'f() { echo "a$1"; }; f b')" = ab ] && ok "dash function" || ko "dash function"
[ "$($B/dash -c 'echo one two | (read a b; echo $b)')" = two ] && ok "dash read in subshell" || ko "dash read in subshell"
[ "$($B/dash -c 'ls /usr/bin/dash.exe >/dev/null && echo forked')" = forked ] && ok "dash runs external (fork/exec)" || ko "dash runs external"
printf 'for i in 1 2 3; do echo $i; done | wc -l\n' > "$t/s.sh"
[ "$($B/dash "$t/s.sh" | tr -d ' ')" = 3 ] && ok "dash script + pipe" || ko "dash script + pipe"
[ "$($B/dash -c 'case abc in a*) echo m;; esac')" = m ] && ok "dash case glob" || ko "dash case glob"
[ "$($B/dash -c 'trap "echo trapped" EXIT; true')" = trapped ] && ok "dash trap EXIT" || ko "dash trap EXIT"
[ "$($B/dash -c 'sleep 5 & sleep 1; kill $!; wait $!; echo $?')" = 143 ] && ok "dash kill + wait status" || ko "dash kill + wait status"
[ -e $B/ash.exe ] && [ "$($B/ash -c 'echo ash')" = ash ] && ok "ash alias" || ko "ash alias"

# rebase
# (upstream rebase exits 1 after --version, on x86_64 too: check the output)
[[ $($B/rebase --version 2>&1) == *"rebase version"* ]] && ok "rebase runs" || ko "rebase runs"
cp $B/msys-z.dll "$t/z.dll"
before=$($B/rebase -i "$t/z.dll" 2>&1)
$B/rebase -b 0x3f0000000 "$t/z.dll" >/dev/null 2>&1
after=$($B/rebase -i "$t/z.dll" 2>&1)
echo "  before: $before"; echo "  after:  $after"
echo "$after" | grep -qi "0x0*3f0000000" && ok "rebase -b sets base on an ARM64 DLL" || ko "rebase -b sets base"
[ -f $B/rebaseall ] && ok "rebaseall present" || ko "rebaseall present"

echo "RESULT: $pass passed, $fail failed"
