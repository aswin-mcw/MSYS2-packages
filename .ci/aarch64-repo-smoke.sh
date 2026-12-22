#!/usr/bin/bash
# Fork only: smoke tests run by the root's own (ARM64) bash; see
# aarch64-repo-native-check.sh.  One PASS/FAIL line per test.

export PATH=/usr/bin LC_ALL=C.UTF-8 TMPDIR=/tmp
T=$(mktemp -d /tmp/smoke.XXXXXX) || { echo "FAIL mktemp"; exit 1; }
cd "$T" || exit 1

# t <name> <regex the output must match> <command...>
t() {
    local name=$1 want=$2 out
    shift 2
    out=$("$@" 2>&1)
    if [[ $? -eq 0 && $out =~ $want ]]; then
        echo "PASS ${name}"
    else
        echo "FAIL ${name}: $(printf '%s' "$out" | head -3 | tr '\n' ' ')"
    fi
}

t "uname -m is aarch64"         '^aarch64$'              uname -m
t "bash"                        'version 5\.'            bash --version
t "dash"                        '^ok$'                   dash -c 'echo ok'
t "coreutils sort/uniq/wc"      '^ *2$'                  sh -c 'printf "b\na\nb\n" | sort | uniq | wc -l'
t "coreutils sha256sum"         '^ba7816bf8f01cfea'      sh -c 'printf abc | sha256sum'
t "grep -E"                     '^foo123$'               sh -c 'printf "x\nfoo123\n" | grep -E "^foo[0-9]+$"'
t "sed"                         '^hello arm$'            sh -c 'echo hello world | sed s/world/arm/'
t "gawk"                        '^6$'                    sh -c 'echo "1 2 3" | awk "{print \$1+\$2+\$3}"'
t "diff"                        '< a'                     sh -c 'echo a > 1; echo b > 2; diff 1 2; true'
t "find"                        './d/f'                  sh -c 'mkdir -p d && touch d/f && find . -name f'
t "which"                       '/usr/bin/bash'          which bash
t "file"                        'ASCII text'             sh -c 'echo hi > x.txt && file x.txt'
t "less"                        'less [0-9]+'            less --version
t "patch"                       'GNU patch'              patch --version
t "gzip round trip"             '^data$'                 sh -c 'echo data | gzip | gzip -d'
t "bzip2 round trip"            '^data$'                 sh -c 'echo data | bzip2 | bzip2 -d'
t "xz round trip"               '^data$'                 sh -c 'echo data | xz | xz -d'
t "zstd round trip"             '^data$'                 sh -c 'echo data | zstd -q | zstd -dq'
t "lz4 round trip"              '^data$'                 sh -c 'echo data | lz4 -q | lz4 -dq'
t "tar + xz archive"            '^d/f$'                  sh -c 'tar -cJf a.tar.xz d && tar -tJf a.tar.xz | grep "^d/f$"'
t "unzip"                       'UnZip [0-9]'            unzip -v
t "pcre2grep"                   '^ab12$'                 sh -c 'echo ab12 | pcre2grep "\\d+$"'
t "openssl sha256"              'ba7816bf8f01cfea'       sh -c 'printf abc | openssl dgst -sha256'
t "openssl genpkey"             'BEGIN PRIVATE KEY'      openssl genpkey -algorithm ed25519
t "ssh -V"                      'OpenSSH_'               ssh -V
t "ssh-keygen"                  'ED25519'                sh -c 'ssh-keygen -q -t ed25519 -N "" -f k && ssh-keygen -lf k.pub'
t "gpg symmetric round trip"    '^secret$'               sh -c 'export GNUPGHOME=$PWD/g; mkdir g; echo secret | timeout 120 gpg --batch -q --no-permission-warning --pinentry-mode loopback --passphrase pw -c 2>/dev/null | timeout 120 gpg --batch -q --no-permission-warning --pinentry-mode loopback --passphrase pw -d 2>/dev/null; r=$?; gpgconf --kill all >/dev/null 2>&1; exit $r'
t "gnutls certtool"             'certtool'               certtool --version
t "vim ex mode"                 '^ARM$'                  sh -c 'echo arm > v.txt && vim -Nes -c "%s/arm/ARM/" -c wq v.txt && cat v.txt'
t "nano"                        'GNU nano'               nano --version
t "tig"                         'tig version'            tig --version
t "sqlite3"                     '^3$'                    sqlite3 :memory: 'select 1+2'
t "util-linux (getopt)"         "-a -- 'x'"              getopt -o a -- -a x
t "dos2unix"                    '^0$'                    sh -c 'printf "a\r\n" > w.txt && dos2unix -q w.txt && tr -dc "\r" < w.txt | wc -c'
t "fork + pipes (200 procs)"    '^200$'                  sh -c 'for i in $(seq 200); do echo $i | cat; done | wc -l'
t "cygpath"                     '^C:\\Windows$'          cygpath -w /c/Windows
t "winsup ps"                   'PID'                    ps
t "make -j4"                    '^ab$'                   sh -c 'mkdir -p mk && cd mk && printf "all: a b\n\t@cat a b | tr -d \"\\\\n\"\na b:\n\t@echo \$@ > \$@\n" > Makefile && make -s -j4'
t "info + install-info"         'Invoking Info'          sh -c 'install-info /usr/share/info/info-stnd.info dir && info -f /usr/share/info/info-stnd.info -n "Invoking Info" -o - | head -1'
t "tclsh + Thread"              '^42 aarch64$'           sh -c 'echo "package require Thread; set t [thread::create {thread::wait}]; puts \"[thread::send \$t {expr {6*7}}] \$tcl_platform(machine)\"; thread::release \$t" | tclsh8.6'
t "msgfmt + gettext"            '^Hallo$'                sh -c 'mkdir -p gt/de/LC_MESSAGES && printf "msgid \"\"\nmsgstr \"Content-Type: text/plain; charset=UTF-8\\\\n\"\n\nmsgid \"Hello\"\nmsgstr \"Hallo\"\n" > gt/de.po && msgfmt -o gt/de/LC_MESSAGES/t.mo gt/de.po && TEXTDOMAINDIR=$PWD/gt LANGUAGE=de LANG=de_DE.UTF-8 gettext -d t Hello'
t "curl file://"                '^hi$'                   sh -c 'echo hi > c.txt && curl -s "file://$PWD/c.txt"'
t "git commit/merge/clone"      '^4 main ok$'            sh -c 'export HOME=$PWD GIT_CONFIG_NOSYSTEM=1 && git config --global user.name t && git config --global user.email t@t && git config --global init.defaultBranch main && git init -q g && cd g && echo 1 > a && git add a && git commit -qm 1 && git checkout -qb s && echo 2 >> a && git commit -qam 2 && git checkout -q main && echo x > b && git add b && git commit -qm 3 && git merge -q --no-edit s && git fsck --no-progress && cd .. && git clone -q "file://$PWD/g" c && echo "$(git -C c rev-list --count HEAD) $(git -C c rev-parse --abbrev-ref HEAD) ok"'
t "curl features"            '^all$'                  sh -c 'f=$(curl -V) && for w in HTTP2 HTTP3 brotli zstd IDN PSL sftp; do case "$f" in *"$w"*) ;; *) echo "no $w"; exit 1 ;; esac; done && echo all'
cd / && rm -rf "$T"
