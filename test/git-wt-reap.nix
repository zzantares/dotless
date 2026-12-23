{
  self,
  pkgs,
  ...
}:

# `git wt reap' removes directories without being asked to, from a timer, so
# its tests script a real repository rather than stubbing one: against a fake
# git they would only be testing the fake.
#
# The case that matters most is the unreachable remote. The reaper must take
# nothing down when it cannot ask the forge what is merged, even though the
# local refs still say a branch is.

pkgs.runCommand "git-wt-reap-test"
  {
    nativeBuildInputs = [
      pkgs.git
      self.packages.${pkgs.system}.pr-tools
    ];
  }
  ''
    export HOME="$PWD/home"
    mkdir -p "$HOME"
    git config --global user.email test@dotless
    git config --global user.name Test
    git config --global init.defaultBranch master
    git config --global advice.detachedHead false

    fail() { echo "FAIL: $*" >&2; exit 1; }

    # A remote with a master branch, and a clone laid out the way `git wt
    # start' lays one out: a bare directory with sibling worktrees.
    git init --bare --quiet remote.git
    git clone --quiet remote.git seed
    (
      cd seed
      echo base > file
      git add file
      git commit --quiet -m base
      git push --quiet origin master
    )

    git clone --bare --quiet remote.git repo/.bare
    (
      cd repo/.bare
      git config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
      git fetch --quiet origin
    )
    git -C repo/.bare worktree add --quiet ../master master

    cd repo/master

    # Four branches, one per outcome.
    make_branch() {
      git worktree add --quiet -b "$1" "../$1" master
      (
        cd "../$1"
        echo "$1" > "$1"
        git add "$1"
        git commit --quiet -m "$1"
      )
    }
    make_branch merged-clean
    make_branch merged-dirty
    make_branch merged-ahead
    make_branch unmerged

    # Everything but `unmerged' lands on the remote's master. By merge, in the
    # master worktree: pushing each branch onto master in turn is rejected,
    # since each one forked from the master the one before it moved past.
    for b in merged-clean merged-dirty merged-ahead; do
      git merge --quiet --no-ff -m "merge $b" "$b"
    done
    git push --quiet origin master
    git fetch --quiet origin

    # ...and then two of them grow a reason to be left alone.
    echo scratch > ../merged-dirty/uncommitted
    (
      cd ../merged-ahead
      echo more > later
      git add later
      git commit --quiet -m later
    )

    echo "== dry run leaves everything on disk =="
    git-wt reap --dry-run 2>dry.log || { cat dry.log >&2; fail "dry run exited non-zero"; }
    grep -q 'would finish merged-clean' dry.log || {
      cat dry.log >&2
      fail "dry run did not name merged-clean"
    }
    for b in merged-clean merged-dirty merged-ahead unmerged; do
      [ -d "../$b" ] || fail "dry run removed ../$b"
    done

    echo "== an unreachable remote reaps nothing =="
    git remote set-url origin "$PWD/../../does-not-exist.git"
    git-wt reap 2>unreachable.log || fail "unreachable remote exited non-zero"
    grep -q 'nothing reaped' unreachable.log || {
      cat unreachable.log >&2
      fail "unreachable remote did not say it reaped nothing"
    }
    [ -d ../merged-clean ] || fail "reaped a worktree while the remote was down"
    git remote set-url origin "$PWD/../../remote.git"

    echo "== the real thing takes only what it can prove =="
    git-wt reap 2>reap.log || fail "reap exited non-zero"
    [ ! -d ../merged-clean ] || {
      cat reap.log >&2
      fail "merged-clean survived"
    }
    [ -d ../merged-dirty ] || fail "merged-dirty was removed despite uncommitted changes"
    [ -d ../merged-ahead ] || fail "merged-ahead was removed despite unpushed commits"
    [ -d ../unmerged ] || fail "unmerged was removed"
    [ -d ../master ] || fail "the main worktree was removed"

    grep -q 'uncommitted changes' reap.log || fail "no reason given for merged-dirty"
    grep -q "not merged into" reap.log || fail "no reason given for unmerged"

    # The branch goes with the worktree, and only that branch.
    git show-ref -q --verify refs/heads/merged-clean && fail "merged-clean branch survived"
    git show-ref -q --verify refs/heads/unmerged || fail "unmerged branch was deleted"

    echo "== a named branch limits what is considered =="
    git merge --quiet --no-ff -m "merge unmerged" unmerged
    git worktree add --quiet -b spare ../spare master
    git push --quiet origin master
    git fetch --quiet origin
    git-wt reap unmerged 2>named.log || fail "named reap exited non-zero"
    [ ! -d ../unmerged ] || fail "the named branch was not reaped"
    [ -d ../spare ] || fail "reap took a branch it was not named"

    # A squash merge folds several commits into one patch, which no patch id
    # matches, so nothing local can prove the branch landed. All that is left
    # is the forge having deleted the branch, which is what --gone trusts - and
    # only when asked. Two commits on purpose: squashing a single commit leaves
    # an identical patch, and `git cherry' sees through that one.
    echo "== a deleted remote branch is taken only with --gone =="
    git worktree add --quiet -b squashed ../squashed master
    (
      cd ../squashed
      echo one > squashed
      git add squashed
      git commit --quiet -m "squashed one"
      echo two >> squashed
      git commit --quiet -am "squashed two"
    )
    git push --quiet -u origin squashed
    git merge --quiet --squash squashed
    git commit --quiet -m "squash squashed"
    git push --quiet origin master
    git push --quiet origin :squashed
    git fetch --quiet --prune origin

    git-wt reap 2>squash.log || fail "squash reap exited non-zero"
    [ -d ../squashed ] || fail "a squash merge was reaped without --gone"
    grep -q 'not merged into' squash.log || fail "no reason given for squashed"

    git-wt reap --gone 2>gone.log || fail "gone reap exited non-zero"
    [ ! -d ../squashed ] || {
      cat gone.log >&2
      fail "--gone did not take a branch whose remote branch is deleted"
    }
    grep -q 'merge unverified' gone.log || fail "--gone did not say the merge was unverified"

    echo "== quiet says nothing about what it kept =="
    git-wt reap --quiet --dry-run 2>quiet.log || fail "quiet reap exited non-zero"
    grep -q '^git wt: kept' quiet.log && fail "--quiet still reported what it kept"

    touch $out
  ''
