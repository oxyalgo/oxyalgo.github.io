#!/usr/bin/env bash
# Merge robot (OXY, 2026-12-17). Same file in every oxyalgo repo; see MERGE-ROBOT.md in oxy-hq.
# Agents push agent/<topic>. The workflow runs `plan`, then this repo's checks on the
# candidate, then `ship` (green) or `report` (red). Never force-pushes the release branch:
# the ship push is a plain fast-forward, so it fails safely if the branch moved.
# Env: RELEASE (release branch), BRANCH (agent/<topic>), GITHUB_REPOSITORY, GH_TOKEN,
#      ATTEMPT (1..3), RUN_URL, GITHUB_OUTPUT, GITHUB_STEP_SUMMARY.
#      HEAD_AUTHOR (optional, "Name <email>"): the release tip must be authored by this identity
#      (Vercel blocks deploys whose head author is not a linked account), so the robot adds an
#      empty "Release" commit by it when the agent's head commit has another author.
#      TO (rollback only): commit to go back to.
set -euo pipefail
cmd="${1:?plan|ship|report}"
topic="${BRANCH#agent/}"
stage_ref="refs/merge-robot/stage/$topic"
result_ref="refs/merge-robot/result/$topic"
out() { echo "$1=$2" >> "$GITHUB_OUTPUT"; }
say() { echo "$*"; echo "$*" >> "$GITHUB_STEP_SUMMARY"; }
prev_ref="refs/merge-robot/previous"

ident() { # rebased commits keep the agent's author; the committer copies the head author
  export GIT_COMMITTER_NAME="$(git log -1 --format=%an "$1")"
  export GIT_COMMITTER_EMAIL="$(git log -1 --format=%ae "$1")"
}

# Result for agents without gh: git fetch origin "+refs/merge-robot/*:refs/merge-robot/*"
# then git log -1 --format=%B refs/merge-robot/result/<topic>
report() {
  local head msg empty c
  head="$(git rev-parse "origin/$BRANCH")"
  msg="$1"$'\n\n'"branch: $BRANCH @ $head"$'\n'"run: $RUN_URL"
  empty="$(git hash-object -t tree -w /dev/null)"
  c="$(git -c user.name=merge-robot -c user.email=merge-robot@oxyalgo.com commit-tree "$empty" -p "$head" -m "$msg")"
  git push -q origin "+$c:$result_ref"
  say "$1"
}

git fetch -q origin "+refs/heads/$RELEASE:refs/remotes/origin/$RELEASE" "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH"
git fetch -q origin "+$stage_ref:$stage_ref" 2>/dev/null || true
base="origin/$RELEASE"
head="$(git rev-parse "origin/$BRANCH")"

case "$cmd" in
plan)
  if git merge-base --is-ancestor "$head" "$base"; then
    say "Nothing to ship: $BRANCH is already in $RELEASE."; out action skip; exit 0
  fi
  if [ -z "$(git cherry "$base" "$head" | grep '^+' || true)" ]; then
    say "Nothing to ship: every commit on $BRANCH is already in $RELEASE."; out action skip; exit 0
  fi
  if git merge-base --is-ancestor "$base" "$head"; then
    cand="$head"; say "Fast-forward candidate $cand."
  else
    git checkout -q -B robot-candidate "$head"
    ident "$head"
    if ! git rebase -q "$base"; then
      git rebase --abort || true
      report "CONFLICT: $BRANCH does not rebase cleanly onto $RELEASE. Not merged. Merge $RELEASE into your branch, fix, push again."
      out action conflict; exit 0
    fi
    cand="$(git rev-parse HEAD)"
    git push -q origin "+$cand:$stage_ref"
    say "Rebased $BRANCH onto $RELEASE: candidate $cand."
  fi
  if [ -n "${HEAD_AUTHOR:-}" ] && [ "$(git log -1 --format='%an <%ae>' "$cand")" != "$HEAD_AUTHOR" ]; then
    an="${HEAD_AUTHOR% <*}"; ae="${HEAD_AUTHOR##*<}"; ae="${ae%>}"
    cand="$(GIT_AUTHOR_NAME="$an" GIT_AUTHOR_EMAIL="$ae" GIT_COMMITTER_NAME="$an" GIT_COMMITTER_EMAIL="$ae" \
      git commit-tree "$cand^{tree}" -p "$cand" -m "Release $BRANCH (merge robot)")"
    git push -q origin "+$cand:$stage_ref"
    say "Added a release commit by $an so the deploy is not blocked: candidate $cand."
  fi
  # GitHub never lets GITHUB_TOKEN push workflow files; those changes go to a PR instead.
  wf="$(git diff --name-only "$base...$cand" -- .github/workflows | tr '\n' ' ')"
  out candidate "$cand"; out action go; out workflows "${wf:-}"
  ;;
ship)
  cand="${CANDIDATE:?}"
  if [ -n "${WORKFLOWS:-}" ]; then
    num="$(gh pr list --head "$BRANCH" --base "$RELEASE" --state open --json number --jq '.[0].number' || true)"
    if [ -z "$num" ]; then
      gh pr create --head "$BRANCH" --base "$RELEASE" --title "Merge robot: $BRANCH (changes workflow files)" \
        --body "Checks are green, but this branch changes workflow files ($WORKFLOWS). GitHub does not let the robot push workflow files, so Eli merges this one by hand. Run: $RUN_URL"
      num="$(gh pr list --head "$BRANCH" --base "$RELEASE" --state open --json number --jq '.[0].number')"
    fi
    report "PR: checks green, but workflow files changed ($WORKFLOWS). Not auto-merged; PR #$num waits for Eli."
    out shipped false; exit 0
  fi
  from="$(git rev-parse "$base")"; out from "$from"
  if git merge-base --is-ancestor "$base" "$cand" && git push -q origin "$cand:refs/heads/$RELEASE"; then
    git push -q origin ":$stage_ref" 2>/dev/null || true
    git push -q origin "+$from:$prev_ref" || true
    report "MERGED: $cand is now on $RELEASE."
    out shipped true; exit 0
  fi
  # The release branch moved while the checks ran: start over on top of it (max 3 tries).
  n="${ATTEMPT:-1}"
  if [ "$n" -lt 3 ]; then
    gh workflow run merge-robot.yml --ref "$BRANCH" -f attempt="$((n + 1))"
    say "$RELEASE moved during the checks. Started try $((n + 1)) of 3."
  else
    report "NOT MERGED: $RELEASE kept moving (3 tries). Push again to retry."
  fi
  out shipped false
  ;;
report)
  report "${2:?message}"
  ;;
rollback)
  # New commit on top of the release tip with the tree of TO (default: the release branch before
  # the robot's last merge). .github is kept from the tip: GITHUB_TOKEN may not change workflows.
  git fetch -q origin "+$prev_ref:$prev_ref" 2>/dev/null || true
  to="${TO:-}"
  [ -n "$to" ] || to="$(git rev-parse -q --verify "$prev_ref")" || { say "No robot merge recorded yet; run again with to=<commit>."; exit 1; }
  to="$(git rev-parse "$to^{commit}")"
  tip="$(git rev-parse "$base")"
  idx="$(mktemp)"; rm -f "$idx"
  tree="$(export GIT_INDEX_FILE="$idx"; git read-tree "$to"; git rm -r -q --cached --ignore-unmatch .github
          if git cat-file -e "$tip:.github" 2>/dev/null; then git read-tree --prefix=.github/ "$tip:.github"; fi
          git write-tree)"
  if [ "$tree" = "$(git rev-parse "$tip^{tree}")" ]; then say "$RELEASE already has the code of $to."; out shipped false; exit 0; fi
  if [ -n "${HEAD_AUTHOR:-}" ]; then an="${HEAD_AUTHOR% <*}"; ae="${HEAD_AUTHOR##*<}"; ae="${ae%>}"
  else an="$(git log -1 --format=%an "$tip")"; ae="$(git log -1 --format=%ae "$tip")"; fi
  c="$(GIT_AUTHOR_NAME="$an" GIT_AUTHOR_EMAIL="$ae" GIT_COMMITTER_NAME="$an" GIT_COMMITTER_EMAIL="$ae" \
       git commit-tree "$tree" -p "$tip" -m "Roll back $RELEASE to ${to:0:12} (merge robot rollback)" -m "Run: $RUN_URL. No history was rewritten.")"
  git push -q origin "$c:refs/heads/$RELEASE"
  git push -q origin "+$tip:$prev_ref" || true
  say "ROLLED BACK: $RELEASE is now $c with the code of $to."
  out shipped true
  ;;
esac
