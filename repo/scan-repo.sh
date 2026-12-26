#!/usr/bin/env bash
# scan-repo.sh [options] <repo-dir>: scan a git repo BEFORE npm install, builds, tests or
# opening it in an editor. Uses only git, grep, find, awk and perl; nothing from the repo runs.
# Works on macOS, Linux and Windows (Git Bash).
#
# What it checks:
#  1-3. The TIP of every branch, remote branch and tag, and the stash (with its index and
#       untracked-files commits): known backdoor markers, the "padding" trick (code pushed
#       off-screen by 300+ spaces on one line) and oversized build configs.
#  4-5. The working tree (including node_modules, if installed): markers and padding, and
#       everything that would run code on install or open.
#  6.   HISTORY: every file version (blob) reachable from any ref, any reflog entry and the
#       stash, not only the tips. Checked for the markers (any file), and in code/config
#       files for the known C2 IPs, the payload's skip-warn node flag and padding. A hit that
#       is no longer at any tip is reported as "dormant in history" with the commits that
#       added and removed it. Dormant hits do not block: they are only dangerous if someone
#       checks out, bisects or builds one of those old commits (repo/install-checkout-guard.sh
#       adds a hook that warns and blocks npm scripts when that happens). Clean blob ids are
#       cached in ~/.cache/stayclean, so later runs only read new file versions.
#
# Options:
#   --no-history       skip section 6 (tips and working tree only)
#   --history-only     only section 6 (hits still at a tip are PAYLOAD, the rest HISTORY)
#   --no-cache         read every blob; do not read or write the cache
#   --fail-on-history  exit 2 when there are dormant hits in history (default: exit 0)
#
# Exit codes: 0 no payload at tips or in the working tree (still read the REVIEW and HISTORY
# lines), 1 payload found, 2 dormant history hits with --fail-on-history, 64 usage.
#
# Part of stayclean: https://github.com/SoroushOsivand/stayclean
# Author: Soroush Osivand. MIT License.

set -u
usage() { echo "usage: $(basename "$0") [--no-history | --history-only] [--no-cache] [--fail-on-history] <git repo dir>"; }
HISTORY=1 TIPS=1 USE_CACHE=1 FAIL_HIST=0 R=""
while [ $# -gt 0 ]; do
  case "$1" in
    --no-history) HISTORY=0 ;;
    --history-only) TIPS=0 ;;
    --no-cache) USE_CACHE=0 ;;
    --fail-on-history) FAIL_HIST=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) usage >&2; exit 64 ;;
    *) [ -n "$R" ] && { usage >&2; exit 64; }; R=$1 ;;
  esac
  shift
done
if [ -z "$R" ] || [ "$HISTORY$TIPS" = 00 ] || ! git -C "$R" rev-parse --git-dir >/dev/null 2>&1; then
  usage; exit 64
fi
cd "$R" || exit 64
# Never let the repo's own config run anything while we look at it.
export GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1
G() { git -c core.fsmonitor=false -c core.hooksPath=/dev/null "$@"; }
T=$(mktemp -d) || exit 64
trap 'rm -rf "$T"' EXIT
TAB=$'\t'

bad=0 dormant=0
hit()    { echo "PAYLOAD  $*"; bad=1; }
review() { echo "REVIEW   $*"; }

# Split so this file does not match its own search. The labels are printed instead of the
# strings, so pasting the output into notes does not plant new hits.
MARKERS=( "global.i='8""-" "global.o='8""-" "global['e""']='" "global['_V""']='8-" "global['!""']='8-" "C2605""21A" "RS2606""05" )
MLABELS=( "global.i"       "global.o"       "global[e]"       "global[_V]"           "global[!]"            "C26 id"     "RS26 id" )
# History, code/config files only: the two C2 IPs and the flag the payload passes to node.
CINDS=(   "181.214.""149.148" "198.105.""127.210" "--skip""warn" )
CLABELS=( "C2 IP 181.214.x"   "C2 IP 198.105.x"   "skip-warn flag" )
GM=(); for m in "${MARKERS[@]}"; do GM+=(-e "$m"); done
CODE_RE='\.(c|m)?(j|t)sx?$|\.json$|rc$|\.vue$|\.svelte$'
MAXB=10485760   # history blobs over 10 MB are counted, not read
is_worktree() { [ "$(G rev-parse --is-inside-work-tree 2>/dev/null)" = true ]; }

# Known false positives, by git blob id (a content hash, so any change to the file breaks
# the match): eslint-plugin-import 2.32.0 lib/rules/no-cycle.js and no-unused-modules.js.
# Babel "retainLines" output pads their JSDoc lines with spaces; the same ids show up in
# independent installs, one committed before the 2026 attack window.
# STAYCLEAN_ALLOW_BLOBS="<id> <id>" adds more.
ALLOW_BLOBS="1451dc1a47687bdb1277017bc60293ad1292f0d8 04e0d6f12bec53c8e1c96f5367a42e5059eb7b5e ${STAYCLEAN_ALLOW_BLOBS:-}"
allowed() { case " $ALLOW_BLOBS " in *" $1 "*) return 0 ;; esac; return 1; }
allow_note() { echo "NOTE     allowlisted known false positive (blob ${2:0:12}): $1"; }

# Every ref tip worth checking: branches, remote branches, tags, and the stash with its
# index (^2) and untracked-files (^3) commits.
REFS=$(G for-each-ref --format='%(refname)' refs/heads refs/remotes refs/tags | grep -v '/HEAD$')
if G rev-parse -q --verify refs/stash >/dev/null; then
  for s in refs/stash refs/stash^2 refs/stash^3; do G rev-parse -q --verify "$s^{commit}" >/dev/null && REFS="$REFS
$s"; done
fi
REFS=$(printf '%s\n' "$REFS" | grep .)
echo "scanning $(printf '%s\n' "$REFS" | grep -c .) refs in $(pwd)"

# "<blob> <ref>:<path>" for every file at every tip, first occurrence of each blob only.
: > "$T/tips"
if [ -n "$REFS" ]; then
  for ref in $REFS; do
    G ls-tree -r "$ref" 2>/dev/null | awk -v ref="$ref" -F'\t' '{ split($1, m, " "); if (m[2] == "blob") print m[3] " " ref ":" $2 }'
  done | awk '!seen[$1]++' > "$T/tips"
fi

if [ $TIPS = 1 ] && [ -n "$REFS" ]; then
  # 1. Known markers at the tips (fixed strings).
  while read -r f; do
    [ -n "$f" ] || continue
    sha=$(G rev-parse -q --verify "$f" 2>/dev/null)
    if allowed "$sha"; then allow_note "$f" "$sha"; else hit "marker in $f"; fi
  done < <(G grep -lF "${GM[@]}" $REFS 2>/dev/null)

  # 2. Padding trick at the tips: each distinct code-file version is checked once.
  grep -E "$CODE_RE" "$T/tips" > "$T/tipcode"
  hits=$(cut -d' ' -f1 "$T/tipcode" | G cat-file --batch 2>/dev/null | perl -e '
    binmode STDIN;
    while (my $h = <STDIN>) {
      my ($sha, $type, $size) = split / /, $h; next unless defined $size;
      my $buf = ""; read(STDIN, $buf, $size); <STDIN>;
      print "$sha\n" if $buf =~ / {300,}\S/;
    }')
  for sha in $hits; do
    where=$(grep -m1 "^$sha " "$T/tipcode" | cut -d' ' -f2-)
    if allowed "$sha"; then allow_note "$where" "$sha"; else hit "300+ space padding in $where"; fi
  done

  # 3. Build configs that are suspiciously large (clean ones are usually well under 3 KB).
  for ref in $REFS; do
    G ls-tree -r -l "$ref" | awk '{print $4, $5}' |
      grep -E '(^| )(.*/)?(babel|postcss|next|jest|rollup|vite|webpack|metro|tailwind|eslint|prettier|vitest|nuxt|svelte|astro)\.config\.(c|m)?(j|t)s$|\.babelrc(\.js)?$' |
      while read -r size f; do [ "$size" -gt 3000 ] && echo "$f ${size}B"; done
  done | sort -u | while read -r f s; do review "large build config $f ($s): open it and look for a very long line"; done
fi

if [ $TIPS = 1 ] && is_worktree; then
  # 4. Working tree: markers and padding (including node_modules, if installed).
  { grep -rlF --exclude-dir=.git "${GM[@]}" . 2>/dev/null | awk '{ print "marker\t" $0 }'
    find . -name .git -prune -o -type f \( -name '*.js' -o -name '*.cjs' -o -name '*.mjs' -o -name '*.ts' -o -name '*.tsx' -o -name '*.jsx' -o -name '*.json' -o -name '*rc' \) -size -5M -print0 2>/dev/null |
      xargs -0 perl -ne 'if (/ {300,}\S/) { print "padding\t$ARGV\n"; close ARGV }' 2>/dev/null
  } | awk -F"\t" '!seen[$2]++' > "$T/wt"
  n=0
  while IFS="$TAB" read -r kind f; do
    sha=$(G hash-object --no-filters -- "$f" 2>/dev/null)
    if allowed "$sha"; then allow_note "working tree $f" "$sha"; continue; fi
    n=$((n + 1)); bad=1
    [ $n -le 40 ] || continue
    if [ "$kind" = marker ]; then hit "marker in working tree $f"; else hit "300+ space padding in working tree $f"; fi
  done < "$T/wt"
  [ $n -gt 40 ] && echo "PAYLOAD  ... and $((n - 40)) more in the working tree"

  # 5. Things that run code on install, on open, or when an AI agent starts in this folder.
  find . -name package.json -not -path '*/node_modules/*' -not -path './.git/*' | while read -r p; do
    perl -0ne 'while (/"(preinstall|install|postinstall|prepare|prepublish|preprepare|postprepare)"\s*:\s*"([^"]*)"/g) { print "REVIEW   lifecycle script in '"$p"': $1 = $2\n" }' "$p"
  done
  for f in .claude .mcp.json CLAUDE.md AGENTS.md .cursor .windsurf .npmrc .yarnrc .yarnrc.yml .pnpmfile.cjs \
           .vscode/tasks.json .vscode/settings.json .vscode/launch.json .devcontainer .husky .githooks .envrc .gitattributes; do
    find . -path ./node_modules -prune -o -path "./$f" -print -o -path "*/$f" -not -path '*/node_modules/*' -print 2>/dev/null |
      while read -r x; do review "runs or configures code: $x"; done
  done
  grep -rhoE '"allow"[^]]*(Bash\((node|npm|npx|curl|python3?|bash|sh)[^)]*\))' --include='settings*.json' . 2>/dev/null | head -1 |
    grep -q . && review "an AI agent settings file pre-approves shell commands (node/npm/curl/python): check .claude/settings*.json"
  find . \( -name package-lock.json -o -name yarn.lock -o -name pnpm-lock.yaml \) -not -path '*/node_modules/*' | while read -r l; do
    grep -oE '(resolved|tarball)["]?:? ?"?(https?|git[^:]*)://[^"]+' "$l" | grep -vE 'registry\.npmjs\.org|registry\.yarnpkg\.com' |
      sort -u | head -5 | while read -r u; do review "non-registry dependency in $l: $u"; done
  done
  grep -qE '^\s*yarnPath:' .yarnrc.yml 2>/dev/null && review "yarnPath in .yarnrc.yml runs a checked-in yarn binary on every yarn command"
  grep -qs 'stayclean-guard' .npmrc && review "the stayclean checkout guard is ARMED here: this checkout holds a known payload blob"
fi

# 6. History: every blob reachable from any ref, any reflog entry and the stash.
if [ $HISTORY = 1 ]; then
  # Cache of blob ids already read and found clean, kept per rule set: when the rules change
  # the key changes and everything is read again. Hits are never cached.
  rules_key=$( { echo "stayclean-history-v1 $MAXB $CODE_RE pad300"; printf '%s\n' "${MARKERS[@]}" "${CINDS[@]}" $ALLOW_BLOBS; } | git hash-object --stdin)
  CDIR="${STAYCLEAN_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/stayclean}/history-$rules_key"
  CC=/dev/null CA=/dev/null
  if [ $USE_CACHE = 1 ] && mkdir -p "$CDIR" 2>/dev/null && touch "$CDIR/clean-code" "$CDIR/clean-any" 2>/dev/null; then
    CC="$CDIR/clean-code" CA="$CDIR/clean-any"
  else
    USE_CACHE=0
  fi

  # "<blob> <c|a> <size> <path>": c = code/config file, a = any other file. rev-list names
  # each blob by the first path it meets, so a blob is classed by that path.
  G rev-list --all --reflog --objects 2>/dev/null |
    G cat-file --batch-check='%(objecttype) %(objectname) %(objectsize) %(rest)' 2>/dev/null |
    RE="$CODE_RE" awk '$1 == "blob" { rest = $0; sub(/^[^ ]+ [^ ]+ [^ ]+ ?/, "", rest)
                                       print $2, (rest ~ ENVIRON["RE"] ? "c" : "a"), $3, rest }' > "$T/blobs"
  total=$(wc -l < "$T/blobs" | tr -d ' ')
  AL="$ALLOW_BLOBS" MAX="$MAXB" awk '
    BEGIN { n = split(ENVIRON["AL"], a, " "); for (i = 1; i <= n; i++) allow[a[i]] = 1 }
    FILENAME == ARGV[1] { cc[$1] = 1; next }
    FILENAME == ARGV[2] { ca[$1] = 1; next }
    ($1 in allow) { next }
    ($1 in cc) || ($2 == "a" && ($1 in ca)) { cached++; next }
    $3 + 0 > ENVIRON["MAX"] + 0 { big++; next }
    { print $1, $2 }
    END { printf "%d %d\n", cached, big > "/dev/stderr" }' "$CC" "$CA" "$T/blobs" > "$T/todo" 2> "$T/counts"
  read -r cached big < "$T/counts"

  cut -d' ' -f1 "$T/todo" | G cat-file --batch 2>/dev/null |
    CLS="$T/todo" OUTC="$T/newc" OUTA="$T/newa" \
    M="$(paste -d"$TAB" <(printf '%s\n' "${MARKERS[@]}") <(printf '%s\n' "${MLABELS[@]}"))" \
    CI="$(paste -d"$TAB" <(printf '%s\n' "${CINDS[@]}") <(printf '%s\n' "${CLABELS[@]}"))" perl -e '
    binmode STDIN;
    my %cls; open(my $f, "<", $ENV{CLS}) or die; while (<$f>) { chomp; my ($s, $c) = split / /; $cls{$s} = $c } close $f;
    my @m  = map { [split /\t/] } grep { length } split /\n/, $ENV{M};
    my @ci = map { [split /\t/] } grep { length } split /\n/, $ENV{CI};
    open(my $oc, ">", $ENV{OUTC}) or die; open(my $oa, ">", $ENV{OUTA}) or die;
    while (my $h = <STDIN>) {
      chomp $h; my ($sha, $type, $size) = split / /, $h; next unless defined $size;
      my $buf = ""; read(STDIN, $buf, $size); <STDIN>;
      my $code = ($cls{$sha} // "a") eq "c";
      my @why = map { "marker " . $_->[1] } grep { index($buf, $_->[0]) >= 0 } @m;
      if ($code) {
        push @why, map { $_->[1] } grep { index($buf, $_->[0]) >= 0 } @ci;
        push @why, "300+ space padding" if $buf =~ / {300,}\S/;
      }
      if (@why) { print "$sha\t", join(", ", @why), "\n" } else { print { $code ? $oc : $oa } "$sha\n" }
    }' > "$T/hits"
  if [ $USE_CACHE = 1 ]; then cat "$T/newc" >> "$CC"; cat "$T/newa" >> "$CA"; fi
  echo "history: $total file versions reachable, $cached already clean in the cache, $(wc -l < "$T/todo" | tr -d ' ') read, ${big:-0} over 10 MB skipped"

  # A hit that is still at a tip blocks. Markers and padding at tips were reported by
  # sections 1-2, so only C2 IP and skip-warn hits are added here (or all, with --history-only).
  : > "$T/attip"
  while IFS="$TAB" read -r sha why; do
    where=$(grep -m1 "^$sha " "$T/tips" | cut -d' ' -f2-)
    [ -n "$where" ] || continue
    echo "$sha" >> "$T/attip"
    case "$why" in
      *"C2 IP"*|*skip-warn*) hit "$why in $where" ;;
      *) [ $TIPS = 0 ] && hit "$why in $where" ;;
    esac
  done < "$T/hits"
  awk 'FILENAME == ARGV[1] { t[$1] = 1; next } !($1 in t)' "$T/attip" "$T/hits" > "$T/dormant"

  if [ -s "$T/dormant" ]; then
    # The commits that added and removed each dormant blob, oldest first (merges show no diff).
    G log --all --reflog --reverse --no-renames --raw --no-abbrev --root --format='@%H %ad' --date=short 2>/dev/null |
      HITS="$T/dormant" awk '
        BEGIN { FS = "\t"; while ((getline l < ENVIRON["HITS"]) > 0) { split(l, a, "\t"); h[a[1]] = 1 } }
        /^@/ { full = substr($1, 2); split(full, q, " "); cur = substr(q[1], 1, 10) " (" q[2] ")"; next }
        /^:/ { split($1, f, " "); o = f[3]; n = f[4]; if (o == n) next
               if ((n in h) && !((n SUBSEP cur) in sa)) { sa[n SUBSEP cur] = 1; if (++na[n] <= 3) add[n] = add[n] (na[n] > 1 ? ", " : "") cur
                                                         if (!(n in p)) p[n] = $2; if (na[n] <= 50) fc[n] = fc[n] " " q[1] }
               if ((o in h) && !((o SUBSEP cur) in sr)) { sr[o SUBSEP cur] = 1; if (++nr[o] <= 3) rem[o] = rem[o] (nr[o] > 1 ? ", " : "") cur
                                                         if (!(o in p)) p[o] = $2 } }
        END { for (s in h) print s "\t" p[s] "\t" add[s] (na[s] > 3 ? " and " (na[s] - 3) " more" : "") "\t" rem[s] (nr[s] > 3 ? " and " (nr[s] - 3) " more" : "") "\t" fc[s] }' > "$T/where"
    while IFS="$TAB" read -r sha why; do
      path="" added="" removed="" firstc=""
      IFS="$TAB" read -r _ path added removed firstc < <(grep -m1 "^$sha$TAB" "$T/where")
      [ -n "$path" ] || path=$(awk -v s="$sha" '$1 == s { sub(/^[^ ]+ [^ ]+ [^ ]+ ?/, ""); print; exit }' "$T/blobs")
      refs=""
      [ -n "$firstc" ] && refs=$(G for-each-ref $(printf -- "--contains %s " $firstc) --format='%(refname)' 2>/dev/null | grep -v '/HEAD$' | sed -E 's#^refs/(heads|remotes|tags)/##')
      nrefs=$(printf '%s\n' "$refs" | grep -c .)
      if [ "$nrefs" -gt 0 ]; then
        reach="in the history of $nrefs ref(s): $(printf '%s\n' "$refs" | head -3 | paste -sd, - | sed 's/,/, /g')$([ "$nrefs" -gt 3 ] && echo ", ...")"
      else
        reach="reachable only from reflogs or the stash"
      fi
      echo "HISTORY  dormant in history: ${path:-?} (blob $sha; $why): added in ${added:-a merge or stash commit}, removed in ${removed:-no plain commit}; $reach"
      dormant=$((dormant + 1))
    done < "$T/dormant"
  fi
fi

echo
if [ $bad = 1 ]; then
  echo "RESULT   PAYLOAD FOUND in $(pwd): do not install, build or open this repo"
  exit 1
fi
if [ $dormant -gt 0 ]; then
  echo "RESULT   no payload at ref tips$([ $TIPS = 1 ] && echo " or in the working tree") of $(pwd); $dormant payload file version(s) dormant in old history: never check out, bisect or build the commits in the HISTORY lines"
  [ $FAIL_HIST = 1 ] && exit 2
  exit 0
fi
echo "RESULT   no payload found in $(pwd)"
exit 0
