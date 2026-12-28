# awk -f newer-pins.awk OLD NEW: prints NEW, with OLD's pin for each action when
# that is a newer release. A pin is `uses: action@<commit> # v1.2.3`. Says on
# standard error which of OLD's pins it replaced without a version to compare.
function pin(line,  p) { # the text after "uses: ", or nothing
  if (!match(line, /uses:[ \t]*[^@ \t]+@[0-9a-f]+([ \t]*# v[0-9][^ \t]*)?/)) return ""
  p = substr(line, RSTART, RLENGTH); sub(/^uses:[ \t]*/, "", p)
  return p
}
function action(p) { return substr(p, 1, index(p, "@") - 1) }
function newer(p, q,  a, b, i) { # whether pin p's version is newer than q's
  if (p !~ /# v/ || q !~ /# v/) return 0
  sub(/^.*# v/, "", p); sub(/^.*# v/, "", q)
  split(p, a, "."); split(q, b, ".")
  for (i = 1; i <= 3; i++) if (a[i] + 0 != b[i] + 0) return a[i] + 0 > b[i] + 0
  return 0
}
FILENAME == ARGV[1] {
  sub(/\r$/, ""); p = pin($0)
  if (p == "") next
  if (p !~ /# v/) bare[++n] = p
  if (!(action(p) in had) || had[action(p)] !~ /# v/ || newer(p, had[action(p)])) had[action(p)] = p
  next
}
{
  p = pin($0)
  if (p != "" && (action(p) in had) && newer(had[action(p)], p)) {
    i = index($0, p)
    $0 = substr($0, 1, i - 1) had[action(p)] substr($0, i + length(p))
    p = had[action(p)]
  }
  if (p != "") now[action(p)] = p
  print
}
END {
  for (i = 1; i <= n; i++) {
    p = bare[i]
    if ((action(p) in now) && index(now[action(p)], p) != 1 && !said[p]++)
      print "pin replaced: " p ", which names no version to compare" > "/dev/stderr"
  }
}
