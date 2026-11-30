#!/bin/bash
# Table test for guard.sh: each case is "expected<TAB>command"; expected is allow or block, run as the Bash tool,
# or allow-ps or block-ps, run as the PowerShell tool.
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
block	gh pr create -R codyduong/dotfiles -t x
block	gh pr create --repo CodyDuong/dotfiles -t x
block	gh issue create -t x -b "see someone/repo"
block	gh pr merge 4 -R someone/repo
block	gh pr review 4 -R someone/repo --approve
block	gh issue delete 4 -R someone/repo
block	gh release create v1 -R someone/repo
block	gh api -X POST repos/someone/repo/issues -f title=x
block	gh pr comment 1 -R someone/repo -b x && gh issue create -R codyduong/x -t y
block	gh pr create -R=codyduong/dotfiles -t x
block	gh pr create --repo https://github.com/codyduong/dotfiles -t x
block	gh pr review 4 -R x/y -ab "lgtm"
block	gh pr review 4 -R x/y --approve=true
block	gh pr review 4 -R x/y -r -b no
block	gh issue create -t x -b "try gh pr list -R foo/bar"
block	gh pr -R x/y merge 4
block	gh issue transfer 5 someone/other -R someone/repo
block	gh pr close 3 -d -R x/y
block	gh issue lock 5 -R x/y
block	gh pr create -R someone/ -t x
block	gh pr create -R git@github.com:codyduong/dotfiles.git -t x
block	gh pr create -R $REPO -t x
block	gh pr create -R "$(gh repo view --json nameWithOwner -q .nameWithOwner)" -t x
block	gh pr review 4 -R someone/repo --approve\necho done
block	gh pr review 4 -R someone/repo -a\necho done
block	gh pr review 4 -R someone/repo -b "LGTM; ship it" --approve
block	gh pr close 3 -R someone/repo -c "dup && stale" -d
block	gh pr review 4 -R someone/repo -b "Looks good.\nThanks!" --approve
block	gh pr review 4 -R someone/repo -b "a 12\\" pipe" --approve -b "x y"
block	gh pr review 4 -R someone/repo -b "a 12`" pipe" --approve -b "x y"
block	gh pr review 4 -R someone/repo -b don\\'t --approve -b 'ok then'
block	gh pr review 4 -R someone/repo $'--approve'
block	gh issue comment 4 -R someone/repo --delete-last
block	echo `date`\ngh pr merge 4
block	gh pr review 4 -R x/y -b "use ls -a here" --comment
block	gh issue create -R other/repo -t x & gh pr merge 5
block	echo x & gh pr merge 5
block	(gh pr merge 5)
block	echo $(gh pr merge 5)
block	{ gh pr merge 5; }
block	if true; then gh pr merge 5; fi
block	for i in 1; do gh pr merge 5; done
block	! gh pr merge 5
block-ps	1..3 | % { gh pr merge $_ }
block-ps	if ($?) { gh pr merge 5 }
allow	gh api repos/a/b --jq '.[] | select(.x)'
allow	gh pr list 2>&1 | head
allow	gh pr review 4 -R someone/repo -b "Looks good.\nThanks!" --comment
allow	gh pr create \\\n  -R someone/repo -t x
allow-ps	gh pr create `\n  -R someone/repo -t x
allow	gh pr list\necho done
allow	gh pr create -R=someone/repo -t x
allow	gh pr create --repo https://github.com/someone/repo -t x
allow	gh pr create -R "someone/repo" -t "a title"
allow	gh pr create -R someone/repo -t x -b "see -R codyduong/x"
allow	gh pr close 3 -R x/y -c "superseded"
allow	gh pr create -R someone/repo -t x -b y
allow	gh issue create -R someone/repo -a @me -t x
allow	gh issue comment 5 --repo=someone/repo -b hi
allow	gh pr create -Rsomeone/repo -t x
allow	gh pr comment 3 -R github.com/someone/repo -b hi
allow	gh pr review 4 -R someone/repo --comment -b "looks good"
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
  # A case writes a newline as \n and a backslash as \\.
  printf -v command '%b' "$command"
  tool=Bash
  if [[ $expected == *-ps ]]; then tool=PowerShell expected=${expected%-ps}; fi
  jq -n --arg t "$tool" --arg c "$command" '{tool_name:$t,tool_input:{command:$c}}' | bash "$guard" 2>/dev/null
  case $? in 0) got=allow ;; 2) got=block ;; *) got=error ;; esac
  if [ "$got" = "$expected" ]; then mark=ok; else mark=FAIL; fail=1; fi
  printf '%-4s %-5s %s\n' "$mark" "$got" "$command"
done <<<"$cases"
exit "$fail"
