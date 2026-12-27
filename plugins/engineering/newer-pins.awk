# awk -f newer-pins.awk OLD NEW: prints NEW, with OLD's pin for each action when
# that is a newer release. A pin is `uses: action@<commit> # v1.2.3`. One with
# no version comment can't be compared, so NEW's stays.
function pin(line,  p) { # the text after "uses: ", or nothing
  if (!match(line, /uses:[ \t]*[^@ \t]+@[0-9a-f]+[ \t]*# v[0-9][0-9.]*/)) return ""
  p = substr(line, RSTART, RLENGTH); sub(/^uses:[ \t]*/, "", p)
  return p
}
function action(p) { return substr(p, 1, index(p, "@") - 1) }
function newer(p, q,  a, b, i) { # whether pin p's version is newer than q's
  sub(/^.*# v/, "", p); sub(/^.*# v/, "", q)
  split(p, a, "."); split(q, b, ".")
  for (i = 1; i <= 3; i++) if (a[i] + 0 != b[i] + 0) return a[i] + 0 > b[i] + 0
  return 0
}
FILENAME == ARGV[1] { p = pin($0); if (p != "" && (!(action(p) in had) || newer(p, had[action(p)]))) had[action(p)] = p; next }
{
  p = pin($0)
  if (p != "" && (action(p) in had) && newer(had[action(p)], p)) {
    i = index($0, p)
    $0 = substr($0, 1, i - 1) had[action(p)] substr($0, i + length(p))
  }
  print
}
