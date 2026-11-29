#!/usr/bin/env bash
# Audits which CPU architecture the Flutter, Dart, JDK and Android build tools
# in the image are built for, and whether Android builds run on the host's own
# architecture without emulation. Used by .github/workflows/android-audit.yml
# and .github/workflows/build.yml. Findings: docs/architecture.md.
#
# Commands:
#   emulation [--disable]
#       On the host. Lists binfmt_misc handlers that hand foreign binaries to an
#       emulator (QEMU, Rosetta, box64, FEX). Fails if one is enabled, or with
#       --disable (needs root) turns them off, so a foreign binary fails with
#       "Exec format error" instead of running emulated.
#   binaries [--require runtime|all] [--gradle-home DIR]
#       In the image. Prints the architecture of each tool. --require runtime
#       fails if Flutter, Dart or the JDK isn't native; --require all fails if
#       any installed tool isn't.
#   e2e OUT WORK
#       In the image. Creates an app with common plugins and a native (CMake +
#       NDK) plugin, then runs `flutter build apk --release` and
#       `flutter build appbundle --release` on empty pub and Gradle caches
#       under WORK, recording every program they run. Writes report.md and
#       results.env to OUT. A failed build doesn't fail the command (the
#       caller judges the results); a project that can't be set up does.
#   aapt2-probe OUT WORK
#       In the image. Builds with Ubuntu's arm64 aapt2 instead of the x86_64
#       one the Android Gradle plugin downloads. Writes probe.md and probe.env.
#
# Needs bash, coreutils and perl, which the image has. e2e and aapt2-probe
# install strace (and aapt2) with apt, so run them in a throwaway container
# with --cap-add SYS_PTRACE --security-opt seccomp=unconfined.

set -euo pipefail
shopt -s nullglob

case "$(uname -m)" in
    x86_64) NATIVE=x86_64 COMPATIBLE="x86_64 x86" ;;
    aarch64) NATIVE=aarch64 COMPATIBLE="aarch64 arm" ;;
    *) echo "Unsupported host: $(uname -m)" >&2; exit 2 ;;
esac

FLUTTER_ROOT="${FLUTTER_ROOT:-/opt/flutter}"
ANDROID_HOME="${ANDROID_HOME:-/opt/android-sdk}"
APT_DONE=""

# ELF helpers ------------------------------------------------------------------

# Architecture name for an ELF e_machine value as 4 hex digits, little-endian
machine_name() {
    case "$1" in
        3e00) echo x86_64 ;;
        b700) echo aarch64 ;;
        0300) echo x86 ;;
        2800) echo arm ;;
        f300) echo riscv64 ;;
        *) echo "machine-0x$1" ;;
    esac
}

# Prints x86_64, aarch64, ..., "script (<interpreter>)", "not ELF" or "missing"
file_arch() {
    local file
    file="$(readlink -f -- "$1" 2>/dev/null || true)"
    if [ -z "$file" ] || [ ! -f "$file" ]; then
        echo missing
        return
    fi
    local header
    header="$(od -An -tx1 -N20 -- "$file" 2>/dev/null | tr -d ' \n')"
    if [[ "$header" == 7f454c46* ]] && [ "${#header}" -eq 40 ]; then
        machine_name "${header:36:4}"
    elif [[ "$header" == 2321* ]]; then
        # "#!/bin/sh" -> sh, "#!/usr/bin/env bash" -> bash
        echo "script ($(head -n1 -- "$file" | cut -c3- | awk '{ n = split($1, p, "/"); print (p[n] == "env" ? $2 : p[n]) }'))"
    else
        echo "not ELF"
    fi
}

is_compatible() {
    local arch
    for arch in $COMPATIBLE; do
        [ "$1" = "$arch" ] && return 0
    done
    return 1
}

# emulation --------------------------------------------------------------------

cmd_emulation() {
    local disable=false
    [ "${1:-}" = --disable ] && disable=true
    local dir=/proc/sys/fs/binfmt_misc
    echo "### Emulation on the host ($NATIVE)"
    echo
    if [ ! -e "$dir/status" ]; then
        echo "binfmt_misc isn't mounted, so the kernel can't pass foreign binaries to an emulator."
        return 0
    fi
    echo "binfmt_misc: $(cat "$dir/status")"
    echo
    echo "| Handler | State | Runs binaries for | Interpreter |"
    echo "| --- | --- | --- | --- |"
    local entry name state interpreter magic offset arch found=0 foreign=0
    for entry in "$dir"/*; do
        name="$(basename "$entry")"
        case "$name" in register | status) continue ;; esac
        found=1
        state="$(head -n1 "$entry")"
        interpreter="$(sed -n 's/^interpreter //p' "$entry")"
        magic="$(sed -n 's/^magic //p' "$entry")"
        offset="$(sed -n 's/^offset //p' "$entry")"
        arch="-"
        if [[ "$magic" == 7f454c46* ]] && [ "${#magic}" -ge 40 ] && [ "${offset:-0}" = 0 ]; then
            arch="$(machine_name "${magic:36:4}")"
        fi
        echo "| $name | $state | $arch | \`$interpreter\` |"
        if [ "$state" = enabled ] && [ "$arch" != - ] && ! is_compatible "$arch"; then
            if $disable; then
                echo 0 > "$entry"
                echo "::warning::Disabled binfmt handler $name ($interpreter), which ran $arch binaries under emulation" >&2
            else
                foreign=1
            fi
        fi
    done
    [ "$found" = 1 ] || echo "| (none) | | | |"
    echo
    if [ "$foreign" = 1 ]; then
        echo "::error::An emulator is registered for foreign binaries, so a native build can't be verified here. Rerun with --disable." >&2
        return 1
    fi
    echo "No emulator handles foreign binaries: an x86_64 program on arm64 (or the reverse) fails with \"Exec format error\"."
}

# binaries ---------------------------------------------------------------------

REQUIRE_FAILED=0

# row CLASS LABEL PATH
row() {
    local class="$1" label="$2" path="$3" arch native
    arch="$(file_arch "$path")"
    if is_compatible "$arch"; then
        native=yes
    elif [[ "$arch" == script* ]]; then
        native="n/a"
    else
        native="**no**"
        if [ "$REQUIRE" = all ] || { [ "$REQUIRE" = runtime ] && [ "$class" = runtime ]; }; then
            REQUIRE_FAILED=1
        fi
    fi
    printf '| %s | %s | `%s` | %s | %s |\n' "$label" "$class" "$path" "$arch" "$native"
}

# rows CLASS LABEL PATH... (paths that don't exist are skipped). A missing
# runtime tool fails --require unless OPTIONAL=1.
rows() {
    local class="$1" label="$2" found=0 path
    shift 2
    for path in "$@"; do
        [ -e "$path" ] || continue
        found=1
        row "$class" "$label" "$path"
    done
    if [ "$found" = 0 ]; then
        printf '| %s | %s | - | - | not installed |\n' "$label" "$class"
        if [ "$class" = runtime ] && [ "$REQUIRE" != none ] && [ "${OPTIONAL:-0}" != 1 ]; then
            REQUIRE_FAILED=1
        fi
    fi
}

# The aapt2 the Android Gradle plugin downloads from Google's Maven repository.
# It's a JAR with the binary inside; Gradle unpacks it into its transforms cache.
maven_aapt2() {
    local gradle_home="$1" jar tmp
    local unpacked=("$gradle_home"/caches/*/transforms/*/transformed/aapt2-*/aapt2)
    if [ "${#unpacked[@]}" -gt 0 ]; then
        rows android "aapt2 (Android Gradle plugin, Maven)" "${unpacked[@]}"
        return
    fi
    local jars=("$gradle_home"/caches/modules-2/files-2.1/com.android.tools.build/aapt2/*/*/aapt2-*-linux.jar)
    if [ "${#jars[@]}" -eq 0 ]; then
        printf '| %s | %s | - | - | not downloaded yet |\n' "aapt2 (Android Gradle plugin, Maven)" android
        return
    fi
    for jar in "${jars[@]}"; do
        tmp="$(mktemp -d)"
        unzip -q -o "$jar" aapt2 -d "$tmp"
        mv "$tmp/aapt2" "$tmp/$(basename "$jar" .jar)"
        row android "aapt2 (Android Gradle plugin, Maven)" "$tmp/$(basename "$jar" .jar)"
        rm -rf "$tmp"
    done
}

# Counts host executables (ELF with a program interpreter, or static) per
# architecture under each directory. Libraries are left out: the Android SDK
# and NDK hold many libraries for the Android devices the app runs on. A few
# executables in the NDK are for Android devices too (aarch64, riscv64).
scan_executables() {
    perl -e '
        use strict; use warnings; use File::Find;
        my ($native, @dirs) = @ARGV;
        my %names = (0x3e => "x86_64", 0xb7 => "aarch64", 0x03 => "x86", 0x28 => "arm", 0xf3 => "riscv64");
        my %compatible = (x86_64 => ["x86_64", "x86"], aarch64 => ["aarch64", "arm"]);
        my %ok = map { $_ => 1 } @{ $compatible{$native} };
        print "| Directory | Executables | By architecture | Not native |\n| --- | --- | --- | --- |\n";
        my @foreign_all;
        for my $dir (@dirs) {
            next unless -d $dir;
            my (%count, @foreign, $total);
            find({ no_chdir => 1, wanted => sub {
                return if -l $_ || !-f _ || !-x _;
                open(my $fh, "<:raw", $_) or return;
                my $n = read($fh, my $h, 64);
                return unless $n && $n == 64 && substr($h, 0, 4) eq "\x7fELF" && ord(substr($h, 4, 1)) == 2;
                my ($type, $machine) = unpack("v v", substr($h, 16, 4));
                my ($phoff) = unpack("Q<", substr($h, 32, 8));
                my ($phentsize, $phnum) = unpack("v v", substr($h, 54, 4));
                my $executable = $type == 2;
                if ($type == 3 && seek($fh, $phoff, 0)) {
                    for (1 .. $phnum) {
                        last unless read($fh, my $ph, $phentsize) == $phentsize;
                        if (unpack("V", $ph) == 3) { $executable = 1; last }
                    }
                }
                close $fh;
                return unless $executable;
                my $arch = $names{$machine} // sprintf("machine-0x%x", $machine);
                $count{$arch}++; $total++;
                push @foreign, $File::Find::name unless $ok{$arch};
            }}, $dir);
            next unless $total;
            my $by = join(", ", map { "$_: $count{$_}" } sort keys %count);
            printf "| `%s` | %d | %s | %s |\n", $dir, $total, $by, @foreign ? scalar(@foreign) : "none";
            push @foreign_all, @foreign;
        }
        if (@foreign_all) {
            print "\n<details><summary>Executables that are not $native (" . scalar(@foreign_all) . ")</summary>\n\n";
            print "- `$_`\n" for (sort @foreign_all)[0 .. ($#foreign_all < 199 ? $#foreign_all : 199)];
            print "- ... and " . (@foreign_all - 200) . " more\n" if @foreign_all > 200;
            print "\n</details>\n";
        }
    ' "$NATIVE" "$@"
}

emulators_in_image() {
    local found="" name
    for name in qemu-x86_64 qemu-x86_64-static qemu-aarch64 qemu-aarch64-static box64 FEXInterpreter FEXLoader; do
        command -v "$name" > /dev/null 2>&1 && found="$found $name"
    done
    if [ -n "$found" ]; then
        echo "::error::Emulators in the image:$found" >&2
        return 1
    fi
    echo "No QEMU, box64 or FEX in the image."
}

cmd_binaries() {
    REQUIRE=none
    local gradle_home="${GRADLE_USER_HOME:-$HOME/.gradle}"
    while [ $# -gt 0 ]; do
        case "$1" in
            --require) REQUIRE="$2"; shift 2 ;;
            --gradle-home) gradle_home="$2"; shift 2 ;;
            *) echo "Unknown option $1" >&2; return 2 ;;
        esac
    done
    local engine="$FLUTTER_ROOT/bin/cache/artifacts/engine"
    local dart_sdk="$FLUTTER_ROOT/bin/cache/dart-sdk"

    echo "### Tool architectures ($NATIVE host, Flutter $(cat "$FLUTTER_ROOT/version" 2>/dev/null || echo "${FLUTTER_VERSION:-?}"))"
    echo
    echo "\`runtime\`: needed for \`flutter test\`, \`flutter analyze\`, \`flutter build web\` and other Dart tooling."
    echo "\`android\`: needed for \`flutter build apk\` and \`flutter build appbundle\`."
    echo
    echo "| Tool | Used for | Path | Architecture | Native |"
    echo "| --- | --- | --- | --- | --- |"
    rows runtime "Dart VM" "$dart_sdk/bin/dart"
    OPTIONAL=1 rows runtime "Dart AOT runtime" "$dart_sdk/bin/dartaotruntime"
    OPTIONAL=1 rows runtime "Dart gen_snapshot (dart compile)" "$dart_sdk/bin/utils/gen_snapshot"
    rows runtime "flutter_tester" "$engine"/linux-*/flutter_tester
    rows runtime "impellerc (shader compiler)" "$engine"/linux-*/impellerc
    rows runtime "font-subset (icon tree shaking)" "$engine"/linux-*/font-subset
    rows runtime "Java (JDK)" "$(readlink -f "$(command -v java)")"
    rows android "gen_snapshot (Flutter AOT for Android)" "$engine"/android-*-release/linux-*/gen_snapshot "$engine"/android-*-profile/linux-*/gen_snapshot
    rows android "aapt2 (SDK build-tools)" "$ANDROID_HOME"/build-tools/*/aapt2
    rows android "aapt (SDK build-tools)" "$ANDROID_HOME"/build-tools/*/aapt
    rows android "zipalign (SDK build-tools)" "$ANDROID_HOME"/build-tools/*/zipalign
    maven_aapt2 "$gradle_home"
    rows android "adb (SDK platform-tools)" "$ANDROID_HOME/platform-tools/adb"
    rows android "clang (NDK)" "$ANDROID_HOME"/ndk/*/toolchains/llvm/prebuilt/*/bin/clang
    rows android "llvm-strip (NDK)" "$ANDROID_HOME"/ndk/*/toolchains/llvm/prebuilt/*/bin/llvm-strip
    rows android "cmake (SDK)" "$ANDROID_HOME"/cmake/*/bin/cmake
    rows android "ninja (SDK)" "$ANDROID_HOME"/cmake/*/bin/ninja
    echo
    echo "### Every host executable, by architecture"
    echo
    scan_executables "$FLUTTER_ROOT/bin/cache" "$ANDROID_HOME" "$(dirname "$(dirname "$(readlink -f "$(command -v java)")")")" \
        "$gradle_home" "${PUB_CACHE:-$HOME/.pub-cache}"
    echo
    emulators_in_image || REQUIRE_FAILED=1
    echo
    if [ "$REQUIRE_FAILED" = 1 ]; then
        echo "::error::Some $REQUIRE tools aren't native $NATIVE binaries (see the table)" >&2
        return 1
    fi
}

# Tracing ----------------------------------------------------------------------

apt_install() {
    if [ -z "$APT_DONE" ]; then
        apt-get -o Acquire::Retries=5 update -qq
        APT_DONE=1
    fi
    DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 install -qq --yes --no-install-recommends "$@" > /dev/null
}

# traced NAME OUT COMMAND... : runs COMMAND under strace, recording every
# execve. Output goes to OUT/build-NAME.log, the exit status to OUT/NAME.status.
#
# The build runs as users run it, daemons and all. strace -f waits for every
# process it traces, so once the build has finished the daemons it left
# running are stopped.
traced() {
    local name="$1" out="$2" status waited=0
    shift 2
    echo "+ $*"
    : > "$out/$name.status"
    {
        strace -f -qq --seccomp-bpf -e trace=execve -e signal=none -o "$out/trace-$name.log" \
            -- bash -c '"$@"; echo "$?" > "$0"' "$out/$name.status" "$@" 2>&1 | tee "$out/build-$name.log"
    } &
    local tracer=$!
    while [ ! -s "$out/$name.status" ] && kill -0 "$tracer" 2> /dev/null && [ "$waited" -lt 3600 ]; do
        sleep 5
        waited=$((waited + 5))
    done
    stop_daemons
    wait "$tracer" || true
    [ -s "$out/$name.status" ] || echo 124 > "$out/$name.status"
    status="$(cat "$out/$name.status")"
    echo "Exit status: $status"
}

# Stops the Java processes a build leaves running: the Gradle daemon and the
# Kotlin compile daemon. (The image has no pkill.)
stop_daemons() {
    local proc
    for proc in /proc/[0-9]*; do
        if [ "$(cat "$proc/comm" 2> /dev/null)" = java ]; then
            kill "${proc#/proc/}" 2> /dev/null || true
        fi
    done
}

# Summarizes strace logs: every program executed, its architecture, and the
# ones that failed with ENOEXEC ("Exec format error": no emulator for it).
# Prints markdown; writes the failed paths to OUT/enoexec.txt.
trace_report() {
    local out="$1"
    shift
    perl -e '
        use strict; use warnings;
        my (%pending, %runs, %enoexec);
        for my $log (@ARGV) {
            open(my $fh, "<", $log) or next;
            while (<$fh>) {
                if (/^(\d+)\s+execve\("((?:[^"\\]|\\.)*)"/) {
                    my ($pid, $path) = ($1, $2);
                    if (/\) = (-?\d+)(?: (\w+))?/) { record($path, $1, $2) } else { $pending{$pid} = $path }
                } elsif (/^(\d+)\s+<\.\.\. execve resumed>.*= (-?\d+)(?: (\w+))?/) {
                    my $path = delete $pending{$1};
                    record($path, $2, $3) if defined $path;
                }
            }
        }
        sub record {
            my ($path, $ret, $err) = @_;
            if ($ret == 0) { $runs{$path}++ }
            elsif (($err // "") eq "ENOEXEC") { $enoexec{$path}++ }
        }
        my %all = map { $_ => 1 } (keys %runs, keys %enoexec);
        for my $path (sort keys %all) {
            printf "%s\t%d\t%d\n", $path, $runs{$path} // 0, $enoexec{$path} // 0;
        }
    ' "$@" > "$out/executed.tsv"

    : > "$out/enoexec.txt"
    local path ran failed arch total=0 foreign_ran=0
    {
        echo "| Program | Architecture | Ran | Exec format error |"
        echo "| --- | --- | --- | --- |"
        while IFS=$'\t' read -r path ran failed; do
            arch="$(file_arch "$path")"
            total=$((total + 1))
            if [ "$failed" -gt 0 ]; then
                echo "$path" >> "$out/enoexec.txt"
            fi
            # Only ELF programs count; a script or a since-deleted file can't tell
            if [ "$ran" -gt 0 ] && [[ "$arch" != script* && "$arch" != "not ELF" && "$arch" != missing ]] \
                && ! is_compatible "$arch"; then
                foreign_ran=$((foreign_ran + 1))
            fi
            echo "| \`$path\` | $arch | $ran | $failed |"
        done < "$out/executed.tsv"
    } > "$out/executed.md"
    echo "$total programs executed. $(wc -l < "$out/enoexec.txt") failed with \"Exec format error\". $foreign_ran non-$NATIVE programs ran."
    echo "$foreign_ran" > "$out/foreign_ran.txt"
}

# Empty pub and Gradle caches
fresh_caches() {
    local work="$1"
    export PUB_CACHE="$work/pub-cache" GRADLE_USER_HOME="$work/gradle"
    rm -rf "$PUB_CACHE" "$GRADLE_USER_HOME"
    mkdir -p "$PUB_CACHE" "$GRADLE_USER_HOME"
}

# zip_has FILE ENTRY... : prints the entries missing from the zip file
zip_missing() {
    local file="$1" entry listing
    shift
    if [ ! -f "$file" ]; then
        echo "$file"
        return
    fi
    listing="$(unzip -Z1 "$file")"
    for entry in "$@"; do
        grep -qxF "$entry" <<< "$listing" || echo "$entry"
    done
}

result_word() {
    [ "$1" = 0 ] && echo "passed" || echo "**failed** (exit $1)"
}

# e2e --------------------------------------------------------------------------

cmd_e2e() {
    local out="$1" work="$2"
    mkdir -p "$out" "$work"
    out="$(readlink -f "$out")"
    work="$(readlink -f "$work")"
    apt_install strace
    fresh_caches "$work"

    cd "$work"
    rm -rf app native_probe
    flutter create --no-pub --platforms android --org dev.audit app
    # A plugin whose C code the NDK compiles with CMake, like sqlite3 or
    # other FFI plugins
    flutter create --no-pub --template plugin_ffi --platforms android --org dev.audit native_probe
    cd app
    # Popular plugins with Android code and Maven (AAR) dependencies
    flutter pub add shared_preferences path_provider url_launcher sqflite webview_flutter \
        'native_probe:{"path":"../native_probe"}' 2>&1 | tail -n 20

    touch "$out/.start"
    traced apk "$out" flutter build apk --release
    traced appbundle "$out" flutter build appbundle --release

    local apk_status aab_status apk_missing aab_missing abi=arm64-v8a
    apk_status="$(cat "$out/apk.status")"
    aab_status="$(cat "$out/appbundle.status")"
    apk_missing="$(zip_missing build/app/outputs/flutter-apk/app-release.apk \
        "lib/$abi/libapp.so" "lib/$abi/libflutter.so" "lib/$abi/libnative_probe.so" classes.dex | xargs)"
    aab_missing="$(zip_missing build/app/outputs/bundle/release/app-release.aab \
        "base/lib/$abi/libapp.so" "base/lib/$abi/libflutter.so" "base/lib/$abi/libnative_probe.so" | xargs)"
    if [ -n "$apk_missing" ] && [ "$apk_status" = 0 ]; then apk_status=missing-output; fi
    if [ -n "$aab_missing" ] && [ "$aab_status" = 0 ]; then aab_status=missing-output; fi

    local summary
    summary="$(trace_report "$out" "$out/trace-apk.log" "$out/trace-appbundle.log")"
    {
        echo "## Android release builds on $NATIVE"
        echo
        echo "Flutter $FLUTTER_VERSION. Empty pub and Gradle caches. Plugins: shared_preferences, path_provider,"
        echo "url_launcher, sqflite, webview_flutter and an FFI plugin built with CMake and the NDK."
        echo
        echo "| Command | Result |"
        echo "| --- | --- |"
        echo "| \`flutter build apk --release\` | $(result_word "$apk_status")${apk_missing:+, missing: $apk_missing} |"
        echo "| \`flutter build appbundle --release\` | $(result_word "$aab_status")${aab_missing:+, missing: $aab_missing} |"
        echo
        echo "$summary"
        echo
        if [ -s "$out/enoexec.txt" ]; then
            echo "Programs the kernel refused to run (\"Exec format error\"):"
            echo
            while read -r path; do echo "- \`$path\`: $(file_arch "$path")"; done < "$out/enoexec.txt"
            echo
        fi
        echo "<details><summary>Every program the builds ran</summary>"
        echo
        cat "$out/executed.md"
        echo
        echo "</details>"
        echo
        cmd_binaries --gradle-home "$GRADLE_USER_HOME" || true
        echo "### Cache locations used"
        echo
        echo "- \`PUB_CACHE=$PUB_CACHE\` ($(du -sh "$PUB_CACHE" | cut -f1))"
        echo "- \`GRADLE_USER_HOME=$GRADLE_USER_HOME\` ($(du -sh "$GRADLE_USER_HOME" | cut -f1))"
        echo "- Downloaded into \`$ANDROID_HOME\` during the build: $(cd "$ANDROID_HOME" && find ndk cmake -mindepth 1 -maxdepth 1 -newer "$out/.start" 2>/dev/null | xargs || true)"
    } > "$out/report.md"

    {
        echo "APK_STATUS=$apk_status"
        echo "AAB_STATUS=$aab_status"
        echo "ENOEXEC=\"$(xargs -r -n1 basename < "$out/enoexec.txt" | sort -u | xargs)\""
        echo "FOREIGN_RAN=$(cat "$out/foreign_ran.txt")"
    } > "$out/results.env"
    cat "$out/results.env"
}

# aapt2-probe ------------------------------------------------------------------

cmd_aapt2_probe() {
    local out="$1" work="$2"
    mkdir -p "$out" "$work"
    out="$(readlink -f "$out")"
    work="$(readlink -f "$work")"
    apt_install strace aapt
    local aapt2=/usr/lib/android-sdk/build-tools/debian/aapt2
    fresh_caches "$work"

    cd "$work"
    rm -rf app
    flutter create --platforms android --org dev.audit app
    cd app
    echo "android.aapt2FromMavenOverride=$aapt2" >> android/gradle.properties

    traced probe-debug "$out" flutter build apk --debug
    traced probe-release "$out" flutter build apk --release

    local summary
    summary="$(trace_report "$out" "$out/trace-probe-debug.log" "$out/trace-probe-release.log")"
    {
        echo "## Probe: Ubuntu's arm64 aapt2 in place of the Android Gradle plugin's"
        echo
        echo "Ubuntu package \`aapt\` $(dpkg-query -W -f '${Version}' aapt), \`$aapt2\` ($(file_arch "$aapt2"))."
        echo "\`$aapt2 version\`: $("$aapt2" version 2>&1 | head -n1)"
        echo "Set with \`android.aapt2FromMavenOverride\` in the app's \`android/gradle.properties\`. Template app, no plugins."
        echo
        echo "| Command | Result |"
        echo "| --- | --- |"
        echo "| \`flutter build apk --debug\` | $(result_word "$(cat "$out/probe-debug.status")") |"
        echo "| \`flutter build apk --release\` | $(result_word "$(cat "$out/probe-release.status")") |"
        echo
        echo "$summary"
        echo
        if [ -s "$out/enoexec.txt" ]; then
            echo "Still x86_64 only:"
            echo
            while read -r path; do echo "- \`$path\`: $(file_arch "$path")"; done < "$out/enoexec.txt"
            echo
        fi
        echo "<details><summary>Every program the builds ran</summary>"
        echo
        cat "$out/executed.md"
        echo
        echo "</details>"
    } > "$out/probe.md"
    {
        echo "PROBE_DEBUG=$(cat "$out/probe-debug.status")"
        echo "PROBE_RELEASE=$(cat "$out/probe-release.status")"
    } > "$out/probe.env"
    cat "$out/probe.env"
}

# main -------------------------------------------------------------------------

command="${1:-}"
shift || true
case "$command" in
    emulation) cmd_emulation "$@" ;;
    binaries) cmd_binaries "$@" ;;
    e2e) cmd_e2e "$@" ;;
    aapt2-probe) cmd_aapt2_probe "$@" ;;
    *) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
