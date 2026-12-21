{ pkgs }:

let
  # Hosts never update inputs: any Nix call is logged and fails.
  fakeNix = pkgs.writeShellScriptBin "nix" ''
    printf 'nix %s\n' "$*" >> "$NJUST_TEST_LOG"
    exit 23
  '';
  # Logs the lock it would activate.
  fakeSwitch = pkgs.writeShellScript "njust-test-switch" ''
    set -euo pipefail
    test "$PWD" = "$HOME/projects/fixture-config"
    printf 'switch %s with %s\n' "$*" "$(cat flake.lock)" >> "$NJUST_TEST_LOG"
    test "''${FAIL_SWITCH:-0}" = 0 || exit 24
  '';
  customNjust = import ../pkgs/njust.nix {
    inherit pkgs;
    repository = "../custom checkout with 'quote";
    switchCommand = [ "false" ];
  };
  njust = import ../pkgs/njust.nix {
    repository = "../home with spaces/projects/fixture-config";
    pkgs = pkgs // {
      nix = fakeNix;
    };
    switchCommand = [
      fakeSwitch
      "switch"
      "--flake"
      ".#test-host"
    ];
  };
in
pkgs.runCommand "njust-tests"
  {
    nativeBuildInputs = [
      njust
      pkgs.git
      pkgs.bashInteractive
      pkgs.fish
    ];
  }
  ''
    export HOME="$TMPDIR/home with spaces"
    export JUST_TEMPDIR="$TMPDIR"
    export NJUST_TEST_LOG="$TMPDIR/commands"
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
    export GIT_AUTHOR_NAME='Njust Test' GIT_AUTHOR_EMAIL='njust@example.invalid'
    export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
    repository="$HOME/projects/fixture-config"
    # A bare remote, and a publisher clone standing in for the builder host,
    # the only writer of flake.lock.
    remote="$TMPDIR/remote.git"
    publisher="$TMPDIR/publisher"
    git init --quiet --bare -b main "$remote"
    git init --quiet -b main "$publisher"
    touch "$publisher/flake.nix"
    printf 'original\n' > "$publisher/flake.lock"
    printf 'original\n' > "$publisher/unrelated"
    git -C "$publisher" add flake.nix flake.lock unrelated
    git -C "$publisher" commit --quiet -m 'test: initialize configuration'
    git -C "$publisher" remote add origin "$remote"
    git -C "$publisher" push --quiet -u origin main
    publish() {
      printf '%s\n' "$1" > "$publisher/flake.lock"
      git -C "$publisher" commit --quiet -am "chore(nix): lock $1"
      git -C "$publisher" push --quiet origin main
    }
    mkdir -p "$(dirname "$repository")" elsewhere
    git clone --quiet "$remote" "$repository"
    # njust must never commit: any attempt is logged and refused.
    cat > "$repository/.git/hooks/pre-commit" <<'EOF'
    #!${pkgs.runtimeShell}
    printf 'commit\n' >> "$NJUST_TEST_LOG"
    exit 1
    EOF
    chmod +x "$repository/.git/hooks/pre-commit"
    local_commit() {
      git -C "$repository" -c core.hooksPath=/dev/null commit --quiet --allow-empty -m "$1"
    }
    cat > "$repository/justfile" <<'EOF'
    update-status host="":
        printf 'status %s\n' "{{ host }}" >> "$NJUST_TEST_LOG"
        test "''${FAIL_STATUS:-0}" = 0
    EOF
    # A caller's project justfile must not affect the global tasks.
    printf 'update:\n    exit 99\n' > elsewhere/justfile
    cd elsewhere

    # Explicit checkout paths are quoted literally, including apostrophes.
    mkdir -p "../custom checkout with 'quote"
    touch "../custom checkout with 'quote/flake.nix"
    ${customNjust}/bin/njust --command pwd > custom-path
    test "$(cat custom-path)" = "$(cd "../custom checkout with 'quote" && pwd)"

    njust > listing
    grep -q update listing

    # Complete from an unrelated project, through the installed shell scripts.
    # Neither completion may run a recipe or use the caller's justfile.
    printf 'update\nupdate-status\n' > expected-completions
    fish --no-config -c '
      source ${njust}/share/fish/vendor_completions.d/njust.fish
      complete -C "njust up" | string split -f 1 \t | sort
    ' > completions
    diff -u expected-completions completions
    fish --no-config -c '
      source ${njust}/share/fish/vendor_completions.d/njust.fish
      complete -C "njust --dry-run up" | string split -f 1 \t | sort
    ' > completions
    diff -u expected-completions completions
    bash --noprofile --norc <<'EOF' > completions
    source ${njust}/share/bash-completion/completions/njust.bash
    COMP_WORDS=(njust up)
    COMP_CWORD=1 COMP_LINE='njust up' COMP_POINT=8 COMP_TYPE=9
    _clap_complete_njust
    printf '%s\n' "''${COMPREPLY[@]}" | sort
    EOF
    diff -u expected-completions completions
    bash --noprofile --norc <<'EOF' > completions
    source ${njust}/share/bash-completion/completions/njust.bash
    COMP_WORDS=(njust --dry-run up)
    COMP_CWORD=2 COMP_LINE='njust --dry-run up' COMP_POINT=17 COMP_TYPE=9
    _clap_complete_njust
    printf '%s\n' "''${COMPREPLY[@]}" | sort
    EOF
    diff -u expected-completions completions

    printf '%s\n' --dry-run > expected-completions
    fish --no-config -c '
      source ${njust}/share/fish/vendor_completions.d/njust.fish
      complete -C "njust --dr" | string split -f 1 \t
    ' > completions
    diff -u expected-completions completions
    bash --noprofile --norc <<'EOF' > completions
    source ${njust}/share/bash-completion/completions/njust.bash
    COMP_WORDS=(njust --dr)
    COMP_CWORD=1 COMP_LINE='njust --dr' COMP_POINT=10 COMP_TYPE=9
    _clap_complete_njust
    printf '%s\n' "''${COMPREPLY[@]}"
    EOF
    diff -u expected-completions completions

    njust --dry-run update
    test ! -e "$NJUST_TEST_LOG"
    test "$(cat "$repository/flake.lock")" = original

    njust update-status
    njust update-status workstation
    printf 'status \nstatus workstation\n' > expected
    diff -u expected "$NJUST_TEST_LOG"
    if FAIL_STATUS=1 njust update-status; then
      echo 'status-task failure was ignored' >&2
      exit 1
    fi
    test "$(cat "$repository/flake.lock")" = original
    rm "$NJUST_TEST_LOG"

    # Up to date: activates without changing anything.
    njust update > output
    grep -qF 'main is up to date with origin/main.' output
    printf 'switch switch --flake .#test-host with original\n' > expected
    diff -u expected "$NJUST_TEST_LOG"

    # `switch` activates the checkout as it is and does not fetch.
    publish one
    : > "$NJUST_TEST_LOG"
    njust switch
    diff -u expected "$NJUST_TEST_LOG"
    test "$(git -C "$repository" rev-parse origin/main)" != "$(git -C "$publisher" rev-parse HEAD)"

    # Behind: fast-forwards, keeping staged and unstaged changes Git allows.
    printf 'staged change\n' > "$repository/unrelated"
    git -C "$repository" add unrelated
    printf 'unstaged change\n' >> "$repository/unrelated"
    : > "$NJUST_TEST_LOG"
    njust update > output
    grep -qF 'Fast-forwarding main by 1 commit(s) from origin/main.' output
    printf 'switch switch --flake .#test-host with one\n' > expected
    diff -u expected "$NJUST_TEST_LOG"
    test "$(git -C "$repository" rev-parse HEAD)" = "$(git -C "$publisher" rev-parse HEAD)"
    test "$(git -C "$repository" diff --cached --name-only)" = unrelated
    test "$(git -C "$repository" show :unrelated)" = 'staged change'
    test "$(tail -1 "$repository/unrelated")" = 'unstaged change'
    git -C "$repository" reset --quiet --hard

    # Ahead only: unpushed local commits are activated as they are.
    local_commit 'local work'
    local_head=$(git -C "$repository" rev-parse HEAD)
    : > "$NJUST_TEST_LOG"
    njust update > output
    grep -qF 'main is 1 commit(s) ahead of origin/main (not pushed); activating it as is.' output
    diff -u expected "$NJUST_TEST_LOG"
    test "$(git -C "$repository" rev-parse HEAD)" = "$local_head"

    # Diverged: nothing is merged and nothing is activated.
    publish two
    : > "$NJUST_TEST_LOG"
    if njust update 2> output; then
      echo 'a divergence was ignored' >&2
      exit 1
    fi
    grep -qF 'main and origin/main have diverged: main has 1 commit(s) that origin/main lacks, and origin/main has 1 commit(s) that main lacks.' output
    grep -qF 'Nothing was merged or activated.' output
    test ! -s "$NJUST_TEST_LOG"
    test "$(git -C "$repository" rev-parse HEAD)" = "$local_head"
    test "$(cat "$repository/flake.lock")" = one
    git -C "$repository" reset --quiet --hard origin/main

    # A failed fetch stops before activation and is not called a divergence.
    publish three
    git -C "$repository" remote set-url origin "$TMPDIR/missing.git"
    if njust update 2> output; then
      echo 'fetch failure was ignored' >&2
      exit 1
    fi
    grep -qF 'Fetching origin/main failed; nothing was changed or activated.' output
    if grep -q diverged output; then exit 1; fi
    test ! -s "$NJUST_TEST_LOG"
    git -C "$repository" remote set-url origin "$remote"

    # Git refuses a fast-forward over a conflicting local change.
    printf 'local edit\n' > "$repository/flake.lock"
    if njust update 2> output; then
      echo 'a refused fast-forward was ignored' >&2
      exit 1
    fi
    grep -qF 'Your local changes to the following files would be overwritten' output
    grep -qF 'Git refused to fast-forward main to origin/main' output
    test ! -s "$NJUST_TEST_LOG"
    test "$(cat "$repository/flake.lock")" = 'local edit'
    git -C "$repository" checkout --quiet -- flake.lock

    # Activation failure is reported after the fast-forward.
    if FAIL_SWITCH=1 njust update; then
      echo 'switch failure was ignored' >&2
      exit 1
    fi
    test "$(cat "$repository/flake.lock")" = three
    printf 'switch switch --flake .#test-host with three\n' > expected
    diff -u expected "$NJUST_TEST_LOG"

    # No case ran Nix or tried to commit.
    if grep -qE '^(nix|commit)' "$NJUST_TEST_LOG"; then exit 1; fi

    rm "$repository/flake.nix"
    if njust update; then
      echo 'missing checkout was ignored' >&2
      exit 1
    fi
    touch "$out"
  ''
