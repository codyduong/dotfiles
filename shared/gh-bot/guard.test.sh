#!/bin/bash
# Table test for guard.sh: each case is "expected<TAB>command"; expected is allow or block.
set -uo pipefail
guard="$(dirname "$0")/guard.sh"

cases=$(cat <<'EOF'
block	gh issue create -t x -b y
block	gh pr merge 4
block	gh release create v1
block	gh repo create foo --private
block	gh pr comment 4 -b hi
block	cd repo && gh pr review 4 --approve
block	GH_TOKEN=x gh issue create -t x
block	env gh issue create -t x
block	echo gh bot; gh issue create -t x
block	& gh issue create -t x
block	gh.exe pr create -t x
block	gh api -X POST repos/a/b/issues
block	gh api repos/a/b/issues -f title=x
block	gh api graphql -f query=mutation{x}
block	git commit -m "a; gh issue create"
allow	gh bot issue create -t x -b y
allow	gh bot pr comment 4 -b "use gh pr list; then x"
allow	gh pr list
allow	gh pr view 4 --json title
allow	gh issue list | head -n 3
allow	gh pr checks 4
allow	gh run watch 1
allow	gh search issues foo
allow	gh auth status
allow	gh api repos/a/b
allow	gh api -X GET repos/a/b -f per_page=100
allow	gh api --method=GET repos/a/b -f per_page=100
allow	git commit -m "mention gh issue create"
allow	ls -la
EOF
)

fail=0
while IFS=$'\t' read -r expected command; do
  jq -n --arg c "$command" '{tool_name:"Bash",tool_input:{command:$c}}' | bash "$guard" 2>/dev/null
  case $? in 0) got=allow ;; 2) got=block ;; *) got=error ;; esac
  if [ "$got" = "$expected" ]; then mark=ok; else mark=FAIL; fail=1; fi
  printf '%-4s %-5s %s\n' "$mark" "$got" "$command"
done <<<"$cases"
exit "$fail"
