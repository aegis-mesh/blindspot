# shellcheck shell=bash
# What the suites expect from data/, worked out from the files themselves and not by the scripts under
# test, so a new line there needs no edit to a test. Run from the repository's root.
#
#   leaks_checked             the number row 05 and section 5 count
#   fix_for KEY VERSION [OS]  the version a tool's row says to update to (OS: mac, the default, linux or win)
#   newest_fix KEY [OS]       the highest fixed version any of the tool's lines names
#   re TEXT                   TEXT with its dots escaped, for has and hasnot

re() { printf '%s\n' "$1" | sed 's/\./\\./g'; }
leaks_checked() {
  _py=$(awk -F '\t' '!/^#/ && NF > 2 { print $3 }' data/bad-pypi.tsv | sort -u | grep -c .)
  _pl=$(awk -F '\t' '!/^#/ && NF > 2' data/platforms.tsv | grep -c .)
  echo $((_py + _pl + 3))   # npm, editor extensions and GitHub Actions count one each
}
newest_fix() { fix_for "$1" "" "${2:-}"; }
fix_for() {
  awk -F '\t' -v key="$1" -v ver="$2" -v os="${3:-mac}" '
    function cmp(a, b,   x, y, i, n, m) {
      n = split(a, x, "."); m = split(b, y, ".")
      for (i = 1; i <= n || i <= m; i++) if (x[i] + 0 != y[i] + 0) return x[i] + 0 < y[i] + 0 ? -1 : 1
      return 0
    }
    !/^#/ && $1 == key && ($3 == "all" || $3 == os) && $6 ~ /(^| )<[0-9]/ {
      k++; lo[k] = "0"; m = split($6, p, " ")
      for (i = 1; i <= m; i++) if (p[i] ~ /^>=/) lo[k] = substr(p[i], 3); else hi[k] = substr(p[i], 2)
    }
    END {
      best = ver == "" ? "0" : ver
      do {
        moved = 0; top = best
        for (i = 1; i <= k; i++)
          if ((ver == "" || (cmp(best, lo[i]) >= 0 && cmp(best, hi[i]) < 0)) && cmp(hi[i], top) > 0) { top = hi[i]; moved = 1 }
        best = top
      } while (moved)
      print best
    }' data/outdated.tsv
}
