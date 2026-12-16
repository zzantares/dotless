fmt:
    nix fmt

# The resulting Cargo.lock is what importCargoLock reads. Needs a connection.
# Re-pin the offline crate set, after editing nix/pkgs/rust-batteries/Cargo.toml.
rust-batteries:
    cd nix/pkgs/rust-batteries && cargo generate-lockfile

# Thin wrapper; cargo-warm is on PATH and runs from anywhere, including as
# `cargo warm`. Listed here for discoverability next to the recipe above.
# Pre-fetch the offline crate set into ~/.cargo, so plain `cargo` resolves it.
cargo-warm:
    cargo-warm

flake-update:
    #!/usr/bin/env bash
    set -euo pipefail

    nixos_status="$(xh 'https://prometheus.nixos.org/api/v1/query?query=channel_revision')"

    nixpkgs_branch="nixos-unstable"
    home_branch="master"
    darwin_branch="master"

    nixpkgs_release=$(jq -r --arg NIXPKGS_BRANCH "$nixpkgs_branch" '
        .data.result[].metric
        | select(.channel==$NIXPKGS_BRANCH and (.status=="rolling" or .status=="stable"))
        | .revision' <<< "$nixos_status")

    home_release=$(git ls-remote "git@github.com:nix-community/home-manager.git" "refs/heads/$home_branch" | awk '{ print $1; }')
    darwin_rev=$(git ls-remote "git@github.com:nix-darwin/nix-darwin.git" "refs/heads/$darwin_branch" | awk '{ print $1; }')

    # The flake inputs to update
    nixpkgs_input="nixpkgs"
    home_input="home-manager"
    darwin_input="nix-darwin"

    echo "Updated revisions:"
    echo -e "    ${nixpkgs_input}\t\t${nixpkgs_branch}\t${nixpkgs_release}"
    echo -e "    ${home_input}\t${home_branch}\t${home_release}"
    echo -e "    ${darwin_input}\t${darwin_branch}\t${darwin_rev}"

    if [[ -z "$nixpkgs_release" || -z "$home_release" || -z "$darwin_rev" ]]; then
        echo "ERROR: Unable to fetch revisions"
        exit
    fi

    # Update the stable revision
    sed -i "s/# ${nixpkgs_branch} at.*/# ${nixpkgs_branch} at $(date +%Y-%m-%d)/g" flake.nix
    sed -i "s/${nixpkgs_input}.url = \"github:NixOS\/nixpkgs?rev=[a-zA-Z0-9]*\"/${nixpkgs_input}.url = \"github:NixOS\/nixpkgs?rev=${nixpkgs_release}\"/" flake.nix

    # Update the home revision
    sed -i "s/# ${home_branch} at.*/# ${home_branch} at $(date +%Y-%m-%d)/g" flake.nix
    sed -i "s/${home_input}.url = \"github:nix-community\/home-manager?rev=[a-zA-Z0-9]*\"/${home_input}.url = \"github:nix-community\/home-manager?rev=${home_release}\"/" flake.nix

    # Update the nix-darwin revision
    sed -i "s/# ${darwin_branch} at.*/# ${darwin_branch} at $(date +%Y-%m-%d)/g" flake.nix
    sed -i "s/${darwin_input}.url = \"github:nix-darwin\/nix-darwin?rev=[a-zA-Z0-9]*\"/${darwin_input}.url = \"github:nix-darwin\/nix-darwin?rev=${darwin_rev}\"/" flake.nix

    # Regenerate the lock file and update non-pinned inputs
    nix flake update

# Newest full release tag for a github repo.
#
# Not `releases/latest`: that marker is hand-settable and goes stale. The list
# endpoint is newest-first, so take its first full release; fall back to sorted
# tags for repos that publish none, which is also where an API error lands.
_latest repo:
    #!/usr/bin/env bash
    set -euo pipefail

    auth=()
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
        auth=("Authorization: Bearer ${GITHUB_TOKEN}")
    fi

    latest=$(xh -b --ignore-stdin --no-check-status \
        "https://api.github.com/repos/{{ repo }}/releases?per_page=20" "${auth[@]}" \
        | jq -r '(if type == "array" then . else [] end)
                 | [.[] | select(.draft == false and .prerelease == false)][0].tag_name // ""')

    if [[ -z "$latest" ]]; then
        latest=$(git ls-remote --refs --tags "https://github.com/{{ repo }}" \
            | grep -oE 'v?[0-9]+\.[0-9]+(\.[0-9]+)?$' | sort -V | tail -1)
    fi

    echo "$latest"

# Tag-pinned github inputs, as `input<TAB>owner/repo<TAB>ref`. Branch-pinned
# ones are skipped: `nix flake update` already moves those.
_pins:
    @jq -r '\
        .nodes as $nodes \
        | .nodes.root.inputs \
        | to_entries[] \
        | select(.value | type == "string") \
        | [.key, $nodes[.value].original] \
        | select(.[1].type == "github" and (.[1].ref // "" | test("^v?[0-9]"))) \
        | [.[0], "\(.[1].owner)/\(.[1].repo)", .[1].ref] \
        | @tsv \
    ' flake.lock

# Report tag-pinned github inputs that have a newer upstream release.
outdated:
    #!/usr/bin/env bash
    set -euo pipefail

    stale=0
    printf "%-14s %-44s %-12s %s\n" INPUT REPO PINNED LATEST

    while IFS=$'\t' read -r input repo pinned; do
        latest=$(just _latest "$repo")

        marker=""
        if [[ -n "$latest" && "$latest" != "$pinned" ]]; then
            marker="  <- newer"
            stale=$((stale + 1))
        fi

        printf "%-14s %-44s %-12s %s%s\n" "$input" "$repo" "$pinned" "${latest:-unknown}" "$marker"
    done < <(just _pins)

    echo
    echo "${stale} input(s) behind. Bump with: just bump <input>..."

# Repin the named inputs to upstream's newest release, then re-lock.
bump +inputs:
    #!/usr/bin/env bash
    set -euo pipefail

    # Read the pin from flake.nix, not from `just _pins`: flake.nix is the file
    # being rewritten, and the two disagree after a hand edit or a failed re-lock.
    for input in {{ inputs }}; do
        url_line=$(grep -E "^[[:space:]]*${input}\.url = \"github:[^\"]+\?ref=[^\"]+\";" flake.nix || true)
        if [[ -z "$url_line" ]]; then
            echo "ERROR: ${input} has no tag-pinned github url in flake.nix" >&2
            exit 1
        fi
        repo=$(sed -E 's|.*"github:([^?]+)\?ref=.*|\1|' <<< "$url_line")
        pinned=$(sed -E 's|.*\?ref=([^"]+)".*|\1|' <<< "$url_line")

        latest=$(just _latest "$repo")
        if [[ -z "$latest" ]]; then
            echo "ERROR: no release found for ${repo}" >&2
            exit 1
        fi

        if [[ "$latest" == "$pinned" ]]; then
            echo "${input}: already at ${latest}"
            continue
        fi

        # The url is a literal, so the tag only moves by rewriting flake.nix.
        url="${input}.url = \"github:${repo}?ref="
        sed -i "s|${url}${pinned}\"|${url}${latest}\"|" flake.nix

        echo "${input}: ${pinned} -> ${latest}"
        nix flake update "$input"
        bumped=1
    done

    # A release can break the overrides an input feeds: `--replace-fail` on
    # upstream source, `.override` arguments.
    if [[ -n "${bumped:-}" ]]; then
        echo
        echo "Run \`just check\` before committing: a new release can break an overlay override."
    fi

# Route to the correct platform-specific check recipe.
check:
    nix flake check --all-systems
    just check-{{ if os() == "macos" { "darwin" } else { "linux" } }}

# Check that the devstation preset builds cleanly as a standalone home-manager
# configuration on Linux (x86_64-linux).
check-linux:
    #!/usr/bin/env bash
    nix --extra-experimental-features "nix-command flakes" build --impure --expr '
      let
        flake = builtins.getFlake (toString ./.);
        hm = flake.inputs.home-manager;
        profile = {
          login = "test";
          flakeRoot = "config";
          shellAliases = {};
          email = "test@example.com";
          emailAddresses = [ "test@example.com" ];
          name = "Test User";
          user = "test";
          alacrittyColors.dark = "yorumi-abyss";
          sshKeys = [];
          identityFile = ".ssh/id_ed25519";
          ohMyZshTheme = "robbyrussell";
        };
        # The sops module references inputs.self; dotless points back at this
        # flake when checked in-tree.
        inputs = flake.inputs // { self = flake; dotless = flake; };
      in
        (hm.lib.homeManagerConfiguration {
          pkgs = import flake.inputs.nixpkgs {
            system = "x86_64-linux";
            config.allowUnfree = true;
            config.android_sdk.accept_license = true;
            overlays = [ flake.overlays.default ];
          };
          extraSpecialArgs = { inherit inputs profile; };
          modules = [
            flake.homeModules.devstation
            {
              home.username = profile.login;
              home.homeDirectory = "/home/${profile.login}";
              home.stateVersion = "24.11";
              sops.validateSopsFiles = false;
            }
          ];
        }).activationPackage
    '

# Check that the devstation preset builds cleanly as a nix-darwin
# configuration that drives home-manager via darwinModules.home-manager.
check-darwin:
    #!/usr/bin/env bash
    nix --extra-experimental-features "nix-command flakes" build --impure --expr '
      let
        flake = builtins.getFlake (toString ./.);
        darwin = flake.inputs.nix-darwin;
        hm = flake.inputs.home-manager;
        profile = {
          login = "test";
          flakeRoot = "config";
          shellAliases = {};
          email = "test@example.com";
          emailAddresses = [ "test@example.com" ];
          name = "Test User";
          user = "test";
          alacrittyColors.dark = "yorumi-abyss";
          sshKeys = [];
          identityFile = ".ssh/id_ed25519";
          ohMyZshTheme = "robbyrussell";
        };
        # The darwin base preset references inputs.dotless.overlays.default and
        # the sops module references inputs.self; both point back at this flake
        # when checked in-tree.
        inputs = flake.inputs // { self = flake; dotless = flake; };
      in
        (darwin.lib.darwinSystem {
          system = "aarch64-darwin";
          specialArgs = { inherit inputs profile; };
          modules = [
            flake.darwinModules.base
            hm.darwinModules.home-manager
            {
              system.stateVersion = 5;
              system.primaryUser = profile.login;
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.extraSpecialArgs = { inherit inputs profile; };
              home-manager.users.${profile.login} = {
                imports = [ flake.homeModules.devstation ];
                home.stateVersion = "24.11";
                sops.validateSopsFiles = false;
              };
            }
          ];
        }).system
    '
