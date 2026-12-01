# Shared helpers for JobHunter scripts (sourced, not run). bash + POSIX awk only.
# yget <file> <block> <key>: scalar value of "block:\n  key: value" (quotes and trailing comments removed)
yget() {
  awk -v blk="$2" -v k="$3" '
    /^[^ #][^:]*:/ { inb = ($0 ~ "^" blk ":") ; next }
    inb && $0 ~ "^[ ]+" k ":" {
      v = $0; sub("^[ ]+" k ":[ ]*", "", v)
      if (v ~ /^'\''/) { sub(/^'\''/, "", v); sub(/'\''[^'\'']*$/, "", v); gsub(/'\'''\''/, "'\''", v) }
      else if (v ~ /^"/) { sub(/^"/, "", v); sub(/"[^"]*$/, "", v); gsub(/\\\\/, "\\", v) }
      else sub(/[ ]+#.*$/, "", v)
      print v; exit
    }' "$1"
}
# ylist <file> <block> <key>: list items ("[a, b]" or "- a" lines) joined by "|", lowercased
ylist() {
  awk -v blk="$2" -v k="$3" '
    /^[^ #][^:]*:/ { inb = ($0 ~ "^" blk ":"); inl = 0; next }
    inb && $0 ~ "^[ ]+" k ":" { v = $0; sub("^[ ]+" k ":[ ]*", "", v); sub(/[ ]+#.*$/, "", v)
      if (v ~ /^\[/) { gsub(/[][]/, "", v); n = split(v, a, ","); for (i = 1; i <= n; i++) add(a[i]); exit }
      inl = 1; next }
    inl && /^[ ]+- / { v = $0; sub(/^[ ]+- [ ]*/, "", v); sub(/[ ]+#.*$/, "", v); add(v); next }
    inl && /^[ ]+[A-Za-z_]+:/ { exit }
    function add(s) { gsub(/^[ "'\'']+|[ "'\'']+$/, "", s); if (s != "") out = out (out == "" ? "" : "|") tolower(s) }
    END { print out }' "$1"
}
# yget_or <file> <block> <key> <default>: yget with a default for missing/empty keys
yget_or() { local v; v="$(yget "$1" "$2" "$3")"; [ -n "$v" ] && echo "$v" || echo "$4"; }
