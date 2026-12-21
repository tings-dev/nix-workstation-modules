# Bring the current checkout to its upstream by fast-forward only. It never
# merges, rebases or commits. Exit status 0 means the checkout may be activated.
set -euo pipefail

if ! branch=$(git symbolic-ref --quiet --short HEAD); then
  echo "The checkout is not on a branch; nothing was fetched or changed." >&2
  exit 1
fi
if ! upstream=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null); then
  echo "Branch $branch has no upstream; set one with git branch --set-upstream-to. Nothing was changed." >&2
  exit 1
fi
remote=$(git config "branch.$branch.remote")
merge=$(git config "branch.$branch.merge")

# Fetch only the upstream branch: this moves its remote-tracking ref and nothing else.
if ! git fetch --no-tags --no-write-fetch-head "$remote" "$merge"; then
  echo "Fetching $upstream failed; nothing was changed or activated." >&2
  exit 1
fi

ahead=$(git rev-list --count '@{upstream}..HEAD')
behind=$(git rev-list --count 'HEAD..@{upstream}')

if ((ahead > 0 && behind > 0)); then
  cat >&2 <<EOF
$branch and $upstream have diverged: $branch has $ahead commit(s) that $upstream lacks, and $upstream has $behind commit(s) that $branch lacks.
Nothing was merged or activated. Reconcile the two branches with Git, then run the update again.
EOF
  exit 1
elif ((behind > 0)); then
  echo "Fast-forwarding $branch by $behind commit(s) from $upstream."
  if ! git merge --ff-only --no-stat '@{upstream}'; then
    echo "Git refused to fast-forward $branch to $upstream (see above); nothing was activated." >&2
    exit 1
  fi
elif ((ahead > 0)); then
  echo "$branch is $ahead commit(s) ahead of $upstream (not pushed); activating it as is."
else
  echo "$branch is up to date with $upstream."
fi
