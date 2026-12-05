#!/bin/bash
# Builds the synthetic-boundary ownership harness against a source tree with
# ASan/UBSan and runs every test in its own process.
#
#   tests/ownership/run.sh <source-root> <fixed|baseline>
#
# <source-root> provides the plugin sources and the bundled 4D Plugin API.
# The harness itself always comes from this script's directory, so the SAME
# harness can be run against an immutable baseline (git archive of the base
# SHA) and against the fixed tree.
#
# In "fixed" mode every test must pass. In "baseline" mode the tests named
# in EXPECTED_BASELINE_FAILURES must fail and every other test (the
# controls) must pass; anything else is a harness or model error.
set -euo pipefail

SRC=$(cd "$1" && pwd)
MODE=$2
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

EXPECTED_BASELINE_FAILURES="
defect_cmd_extract_options_and_file
defect_cmd_set_option_tokenizer_file
defect_dormant_file_object_to_data_empty_owner
defect_dormant_file_object_to_data_releases_borrowed_input
defect_ob_get_a_result_not_cleared
defect_ob_get_b_wrong_kind_not_cleared
defect_ob_get_c_reference_not_released
defect_ob_get_n_wrong_kind_not_cleared
defect_ob_get_o_reference_not_released
defect_object_to_path_folder_not_cleared
guard_dormant_file_object_to_data_size_error
# lifecycle change (issue #19): the fixed sources initialise PDFium/GMime/cmark
# on the first Extract, not at kInitPlugin - this control fails against sources
# from before that change, where kInitPlugin did the initialisation
control_init_deinit
guard_ob_get_error_result_untouched
guard_object_to_path_path_error
guard_object_to_path_platform_path_error
"

SAN="-g -O1 -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=undefined"
# Same header search paths as the Xcode project; extractor libraries are
# never linked (see boundary_stubs.cpp).
INC=(-I "$SRC/4D Plugin API" -I "$SRC/4D Plugin API/Classes" -I "$SRC/support" -I "$SRC/parsers"
     -I "$SRC" -I "$SRC/include" -I "$SRC/include/gmime-3.0" -I "$SRC/include/glib-2.0" -I "$HERE")
WARN="-w"

objs=()
cc() { # <lang> <file> [extra flags...]
    local lang=$1 file=$2; shift 2
    local o="$OUT/$(basename "$file").o"
    xcrun clang $SAN $WARN -x "$lang" "${INC[@]}" "$@" -c "$file" -o "$o"
    objs+=("$o")
}

cc c "$SRC/4D Plugin API/4DPluginAPI.c" -Wno-multichar -Wno-error=int-conversion
cc objective-c++ "$SRC/4D Plugin API/Classes/C_TEXT.cpp" -std=c++17 -fno-objc-arc
cc objective-c++ "$SRC/support/4DPlugin-JSON.cpp" -std=c++17
# engine_harness.cpp #includes 4DPlugin-Universal-Document-Parser.cpp from $SRC.
cc objective-c++ "$HERE/engine_harness.cpp" -std=c++17 -fno-objc-arc
cc objective-c++ "$HERE/boundary_stubs.cpp" -std=c++17 -fno-objc-arc

xcrun clang++ $SAN "${objs[@]}" -framework Foundation -framework CoreFoundation -framework CoreGraphics -o "$OUT/harness"

export ASAN_OPTIONS=abort_on_error=0:halt_on_error=1
export UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1

bad=0
for t in $("$OUT/harness" --list); do
    if "$OUT/harness" "$t" >"$OUT/$t.log" 2>&1; then got=pass; else got=fail; fi
    expect=pass
    if [ "$MODE" = baseline ] && grep -qx "$t" <<<"$EXPECTED_BASELINE_FAILURES"; then expect=fail; fi
    if [ "$got" = "$expect" ]; then status=OK; else status=UNEXPECTED; bad=1; fi
    printf '%-12s %-5s (expected %-4s) %s\n' "$status" "$got" "$expect" "$t"
    if [ "$got" = fail ]; then sed 's/^/    | /' "$OUT/$t.log"; fi
    # A sanitizer report is never an expected outcome in either mode.
    if grep -qE 'ERROR: AddressSanitizer|runtime error:|ENGINE VIOLATION' "$OUT/$t.log"; then
        echo "UNEXPECTED   sanitizer/engine violation in $t"; bad=1
    fi
done

if [ $bad -ne 0 ]; then echo "RESULT ($MODE): FAILED"; exit 1; fi
echo "RESULT ($MODE): all outcomes as expected"
