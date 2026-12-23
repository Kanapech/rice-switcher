#!/usr/bin/env fish
# ╔══════════════════════════════════════════════════════╗
# ║  rice — Fish rice manager                           ║
# ║  deps: dasel, chezmoi                               ║
# ╚══════════════════════════════════════════════════════╝

set -g CONFIG_DIR  ~/.config/rice-switcher
set -g CONFIG_FILE $CONFIG_DIR/config.fish
set -g STATE_FILE  $CONFIG_DIR/active

function rice
    # ── Bootstrap ─────────────────────────────────────────────────────────
    if not test -f $CONFIG_FILE
        echo "First run — where should the rice library live?"
        echo "  1) ~/.local/share/rices  (XDG standard)"
        echo "  2) ~/dotfiles/rices      (in-repo)"
        echo "  3) Custom path"
        read -P "Choice [1/2/3]: " _choice

        switch $_choice
            case 1; set rice_base ~/.local/share/rices
            case 2; set rice_base ~/dotfiles/rices
            case 3
                read -P "Enter path: " rice_base
                set rice_base (eval echo $rice_base)
            case '*'
                echo "Invalid choice"; return 1
        end

        mkdir -p $CONFIG_DIR
        echo "set -gx RICE_BASE $rice_base" > $CONFIG_FILE
        echo "Saved to $CONFIG_FILE"
    end

    source $CONFIG_FILE

    # ── Dispatch ───────────────────────────────────────────────────────────
    switch $argv[1]
        case switch; cmd_switch $argv[2..]
        case list ls; cmd_list
        case status; cmd_status
        case session; cmd_session $argv[2..]
        case doctor; cmd_doctor $argv[2..]
        case ''
            echo "Usage: rice [switch <name> [--yes] | session <hyprland|umbriel> [--yes] [--no-prompt] | list | status | doctor [name...]]"
        case '*'
            echo "Unknown command: $argv[1]"; return 1
    end
end

# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# Internal helpers
# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

function _manifest
    echo "$RICE_BASE/$argv[1]/manifest.toml"
end

function _rice_exists
    test -d "$RICE_BASE/$argv[1]"
end

function _active_rice
    test -f $STATE_FILE && cat $STATE_FILE || echo "none"
end

function _expand
    echo $argv[1] | string replace -r '^~' $HOME
end

function _dasel
    dasel query -i toml -o json $argv[2] < $argv[1] 2>/dev/null \
        | string trim -c '"'
end

function _get_symlinks
    set -l manifest (_manifest $argv[1])
    test -f $manifest || return
    dasel query -i toml -o json 'symlinks' < $manifest \
        | jq -r 'to_entries[] | "\(.key)\t\(.value)"'
end

function _get_inherit
    _dasel (_manifest $argv[1]) 'inherit.base'
end

# Packages declared by a rice (manifest `packages = [...]`, top-level)
function _get_packages
    set -l name $argv[1]
    set -l manifest (_manifest $name)
    test -f "$manifest"; or return 0
    dasel query -i toml -o json 'packages' < "$manifest" 2>/dev/null \
        | jq -r 'if type == "array" then .[] else empty end' 2>/dev/null
    set -l inherit (_get_inherit $name)
    test -n "$inherit"; and _get_packages $inherit
end

# Compositor package name for a session target
function _compositor_pkg
    switch $argv[1]
        case hyprland; echo hyprland
        case umbriel;  echo umbriel
    end
end

# Which of the given packages are not installed (pacman provides-aware)
function _missing_pkgs
    set -l missing
    for p in $argv
        if command -q pacman
            if not pacman -T $p >/dev/null 2>&1
                set -a missing $p
            end
        else if not command -q $p
            set -a missing $p
        end
    end
    for p in $missing
        echo $p
    end
end

function _missing_packages
    _missing_pkgs (_get_packages $argv[1])
end

function _install_packages
    test (count $argv) -gt 0; or return 0
    if command -q paru
        paru -S --needed $argv
    else if command -q yay
        yay -S --needed $argv
    else if command -q pacman
        sudo pacman -S --needed $argv
    else
        echo "  [error] no package manager found (pacman/paru/yay)"
        return 1
    end
end

# Ensure a list of packages is installed: prompt (TTY) or auto-install (--yes).
# Returns 0 when everything is present, 1 when missing/declined/failed.
function _ensure_pkgs
    set -l label $argv[1]
    set -l assume_yes $argv[2]
    set -l no_prompt $argv[3]
    set -l wanted $argv[4..]
    set -l missing (_missing_pkgs $wanted)
    test (count $missing) -eq 0; and return 0

    echo "  [missing] packages for '$label': $missing"
    set -l install 0
    if test "$assume_yes" = 1
        set install 1
    else if test "$no_prompt" = 0; and isatty stdin
        read -l -P "  Install missing packages now? [y/N] " ans
        switch $ans
            case y Y yes YES Yes
                set install 1
        end
    end

    if test $install -eq 0
        echo "  install with: sudo pacman -S --needed $missing"
        return 1
    end

    if not _install_packages $missing
        echo "  [error] package installation failed"
        return 1
    end

    set missing (_missing_pkgs $wanted)
    if test (count $missing) -gt 0
        echo "  [error] still missing after install: $missing"
        return 1
    end
    echo "  [ok] packages installed"
    return 0
end

# Paths in old manifest absent from new manifest (and its base) → ghost paths
function _symlink_diff
    set -l old_rice $argv[1]
    set -l new_rice $argv[2]

    set -l new_dsts
    for line in (_get_symlinks $new_rice)
        set -a new_dsts (_expand (echo $line | cut -f2))
    end

    set -l new_inherit (_get_inherit $new_rice)
    if test -n "$new_inherit"
        for line in (_get_symlinks $new_inherit)
            set -a new_dsts (_expand (echo $line | cut -f2))
        end
    end

    for line in (_get_symlinks $old_rice)
        set -l dst (_expand (echo $line | cut -f2))
        if not contains $dst $new_dsts
            echo $dst
        end
    end
end

function _link
    set -l src $argv[1]
    set -l dst $argv[2]

    if not test -e $src
        echo " [warn] source missing: $src"
        return 1
    end

    # If dst exists and is not a symlink
    if test -e $dst && not test -L $dst
        if test -d $dst
            # It's a directory
            if test -n "(ls -A $dst 2>/dev/null)"
                echo " [warn] $dst is a non-empty directory — skipping (backup manually)"
                return 1
            end
            rmdir $dst 2>/dev/null
        else
            # It's a regular file
            echo " [warn] $dst exists and is not a symlink — skipping (backup manually)"
            return 1
        end
    end

    # Remove existing symlink if any
    test -L $dst && rm $dst

    # Create parent directory (works for both files and dirs)
    mkdir -p (dirname $dst)

    # Create symlink (works for both files and dirs)
    ln -s $src $dst
    echo " [link] "(basename $src)" → $dst"
end

function _unlink
    set -l dst $argv[1]
    if test -L $dst
        rm $dst
        echo "  [unlink] $dst"
    else if test -d $dst
        rm -rf $dst
        echo "  [rm -rf] $dst"
    end
end

# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# Validation
# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

function _validate_rice
    set -l name $argv[1]
    set -l base "$RICE_BASE/$name"
    set -l errors 0

    # Manifest
    if not test -f "$base/manifest.toml"
        echo "  [error] manifest.toml missing"
        set errors (math $errors + 1)
    end

    # Scripts
    for script in start.sh stop.sh
        if not test -f "$base/scripts/$script"
            echo " [warn] scripts/$script not defined (no lifecycle hooks for this rice)"
        else if not test -x "$base/scripts/$script"
            echo "  [error] scripts/$script not executable  (fix: chmod +x)"
            set errors (math $errors + 1)
        end
    end

    # Symlink sources exist
    for line in (_get_symlinks $name)
        set -l src (echo $line | cut -f1)
        if not test -e "$base/$src"
            echo "  [error] manifest declares '$src' but path does not exist"
            set errors (math $errors + 1)
        end
    end

    # Custom validators: [validate] name = "cmd", run from the rice root
    set -l checks (dasel query -i toml -o json 'validate' < "$base/manifest.toml" 2>/dev/null \
        | jq -r 'to_entries[]? | "\(.key)\t\(.value)"')
    for line in $checks
        set -l vname (echo $line | cut -f1)
        set -l vcmd (echo $line | cut -f2)
        if not bash -c "cd '$base' && $vcmd" >/dev/null 2>&1
            echo " [error] validate.$vname failed: $vcmd"
            set errors (math $errors + 1)
        end
    end

    # Inherit target exists
    set -l inherit (_get_inherit $name)
    if test -n "$inherit" && not _rice_exists $inherit
        echo "  [error] inherit.base = '$inherit' but that rice does not exist"
        set errors (math $errors + 1)
    end

    # Metadata (warn only — non-blocking)
    if test -f "$base/manifest.toml"
        for field in author description version
            if test -z (_dasel "$base/manifest.toml" "metadata.$field")
                echo "  [warn] metadata.$field is not set"
            end
        end
    end

    return $errors
end

# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
# Commands
# ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

function cmd_switch
    set -l target
    set -l assume_yes 0
    set -l no_prompt 0
    for arg in $argv
        switch $arg
            case --yes -y
                set assume_yes 1
            case --no-prompt
                set no_prompt 1
            case '*'
                test -z "$target"; and set target $arg
        end
    end

    if not _rice_exists $target
        echo "Rice '$target' not found in $RICE_BASE"; return 1
    end

    set -l current (_active_rice)
    set -l inherit  (_get_inherit $target)

    # ── Gate: validate before touching anything ───────────────────────────────
    echo "--> Validating: $target"
    _validate_rice $target
    if test $status -gt 0
        echo "  [abort] fix the errors above before switching"
        return 1
    end
    echo "  [ok]"

    # ── Gate: packages — ask/install before tearing down the current rice ────
    if not _ensure_pkgs $target $assume_yes $no_prompt (_get_packages $target)
        echo "  [abort] missing packages for '$target' — nothing was changed"
        return 1
    end

    echo "==> Switching: $current → $target"

    # ── Step 1: chezmoi apply — files must exist on disk before symlinking ────
    echo "--> chezmoi apply"
    set -l chezmoi_data (chezmoi source-path)/.chezmoidata.toml
    if test -f $chezmoi_data
        sed -i "s/^active = .*/active = \"$target\"/" $chezmoi_data
    end
    chezmoi apply --no-tty
    echo "  [ok]"

    # ── Step 2: Teardown current rice ─────────────────────────────────────────
    if test "$current" != none && _rice_exists $current && test "$current" != $target
        echo "--> Teardown: $current"

        set -l stop_sh "$RICE_BASE/$current/scripts/stop.sh"
        test -x $stop_sh && bash $stop_sh
        # Nuke ghost paths (in old manifest, absent from new)
        for dst in (_symlink_diff $current $target)
            _unlink $dst
        end
        
        # Remove shared links
        for line in (_get_symlinks $current)
            set -l dst (_expand (echo $line | cut -f2))
            test -L $dst && rm $dst
        end
    end

    set -l stop_sh "$RICE_BASE/$target/scripts/stop.sh"
    if test -x $stop_sh
        bash $stop_sh
    end

    # ── Step 3: Setup new rice ────────────────────────────────────────────────
    echo "--> Setup: $target"

    # Inherit links first
    if test -n "$inherit" && _rice_exists $inherit
        echo "  [inherit] $inherit"
        for line in (_get_symlinks $inherit)
            set -l src (echo $line | cut -f1)
            set -l dst (_expand (echo $line | cut -f2))
            _link "$RICE_BASE/$inherit/$src" $dst
        end
    end
    
    # Target links second
    for line in (_get_symlinks $target)
        set -l src (echo $line | cut -f1)
        set -l dst (_expand (echo $line | cut -f2))
        _link "$RICE_BASE/$target/$src" $dst
    end

    # Start the new rice
    set -l start_sh "$RICE_BASE/$target/scripts/start.sh"
    if test -x $start_sh
        nohup bash $start_sh > /dev/null 2>&1 &
        disown
    end

    # ── Step 4: Persist active state ──────────────────────────────────────────
    echo $target > $STATE_FILE
    echo "==> Active rice: $target ✓"
end

# ─────────────────────────────────────────────────────────────────────────────

function cmd_list
    set -l current (_active_rice)
    echo "Available rices in $RICE_BASE:"
    echo ""
    for dir in $RICE_BASE/*/
        set -l name    (basename $dir)
        set -l mf      "$dir/manifest.toml"
        set -l desc    (_dasel $mf 'metadata.description' || echo "—")
        set -l version (_dasel $mf 'metadata.version'     || echo "?")
        set -l marker  "  "
        test "$name" = "$current" && set marker "* "
        printf "%s%-16s v%-8s %s\n" $marker $name $version $desc
    end
end

# ─────────────────────────────────────────────────────────────────────────────

function cmd_status
    set -l current (_active_rice)
    set -l mf      (_manifest $current)

    echo "Active rice : $current"
    echo "Session     : "(cat /etc/rice/compositor 2>/dev/null || echo hyprland)
    echo "Rice base   : $RICE_BASE"

    if test -f $mf
        echo "Author      : "(_dasel $mf 'metadata.author'      || echo "unknown")
        echo "Version     : "(_dasel $mf 'metadata.version'     || echo "?")
        echo "Description : "(_dasel $mf 'metadata.description' || echo "—")
        set -l inherit (_get_inherit $current)
        test -n "$inherit" && echo "Inherits    : $inherit"
    end

    echo ""
    echo "Symlinks:"
    if test "$current" != none
        for line in (_get_symlinks $current)
            set -l dst (_expand (echo $line | cut -f2))
            test -L $dst \
                && echo "  ✓ $dst" \
                || echo "  ✗ $dst  (broken or missing)"
        end
    end
end

# ─────────────────────────────────────────────────────────────────────────────

function _doctor_session
    set -l problems 0
    echo "--> Session layer"
    set -l knob (cat /etc/rice/compositor 2>/dev/null)
    if not contains -- $knob hyprland umbriel
        echo "  [warn] /etc/rice/compositor = '$knob' (expected hyprland|umbriel)"
        set problems (math $problems + 1)
    end

    # Only the active compositor is required; the other one is optional.
    set -l active hyprland
    test "$knob" = umbriel; and set active umbriel
    set -l active_bins
    set -l other_bins
    if test "$active" = umbriel
        set active_bins umbriel start-umbriel
        set other_bins hyprland start-hyprland
    else
        set active_bins hyprland start-hyprland
        set other_bins umbriel start-umbriel
    end
    for b in $active_bins
        if not command -q $b
            echo "  [warn] $b not found (active compositor: $active)"
            set problems (math $problems + 1)
        end
    end
    for b in $other_bins
        if not command -q $b
            echo "  [info] $b not installed (inactive compositor — not required)"
        end
    end
    if not test -f /usr/local/share/wayland-sessions/rice.desktop
        echo "  [warn] /usr/local/share/wayland-sessions/rice.desktop missing"
        set problems (math $problems + 1)
    end
    set -l has_nvidia 0
    for dev in /sys/bus/pci/devices/*/vendor
        test -r "$dev"; or continue
        if test (cat "$dev" 2>/dev/null) = 0x10de
            set has_nvidia 1
            break
        end
    end
    if test $has_nvidia -eq 1
        set -l ms (cat /sys/module/nvidia_drm/parameters/modeset 2>/dev/null)
        if test "$ms" != Y
            echo "  [warn] NVIDIA present but nvidia_drm.modeset='$ms' (not Y) — compositor may fail"
            set problems (math $problems + 1)
        end
    end
    test $problems -eq 0; and echo "  [ok]"
    return $problems
end

function cmd_doctor
    set -l targets $argv

    if test (count $targets) -eq 0
        for dir in $RICE_BASE/*/
            set -a targets (basename $dir)
        end
    end

    set -l total_errors 0

    for name in $targets
        echo "--> Validating: $name"
        if not _rice_exists $name
            echo "  [error] rice '$name' not found in $RICE_BASE"
            set total_errors (math $total_errors + 1)
            continue
        end

        set -l errs 0
        _validate_rice $name
        if test $status -gt 0
            set errs 1
        end
        if test $errs -eq 0
            echo "  [ok]"
        else
            set total_errors (math $total_errors + 1)
        end
    end

    _doctor_session
    set total_errors (math $total_errors + $status)

    if test $total_errors -eq 0
        echo "All rices valid."
    else
        echo "$total_errors error(s) found."
        return 1
    end
end

# ─────────────────────────────────────────────────────────────────────────────
function cmd_session
    set -l target
    set -l assume_yes 0
    set -l no_prompt 0
    for arg in $argv
        switch $arg
            case --yes -y
                set assume_yes 1
            case --no-prompt
                set no_prompt 1
            case '*'
                test -z "$target"; and set target $arg
        end
    end
    if not contains -- $target hyprland umbriel
        echo "Usage: rice session <hyprland|umbriel> [--yes] [--no-prompt]"
        return 1
    end

    # ── Current compositor = the knob the dispatcher reads ────────────────
    set -l current (cat /etc/rice/compositor 2>/dev/null)
    test -z "$current"; and set current hyprland

    # Sanity: autologin must point at the Rice dispatcher entry (SDDM or greetd)
    set -l sddm_conf /etc/sddm.conf.d/autologin.conf
    if test -f $sddm_conf
        set -l sddm_session (grep -h '^Session=' $sddm_conf 2>/dev/null | head -1 | cut -d= -f2)
        if test "$sddm_session" != rice
            echo " [warn] SDDM autologin Session='$sddm_session' (expected 'rice') — dispatcher not wired?"
        end
    end
    set -l greetd_conf /etc/greetd/config.toml
    if test -f $greetd_conf; and grep -q '^[[:space:]]*\[initial_session\]' $greetd_conf 2>/dev/null
        set -l greetd_cmd (awk '
            /^[[:space:]]*\[/ {
                in_initial = ($0 ~ /^[[:space:]]*\[initial_session\][[:space:]]*$/)
                next
            }
            in_initial && /^[[:space:]]*command[[:space:]]*=/ {
                sub(/^[^=]*=[[:space:]]*/, "")
                gsub(/^"|"[[:space:]]*$/, "")
                print
                exit
            }
        ' $greetd_conf 2>/dev/null)
        if not string match -q '*rice-session-launch*' -- "$greetd_cmd"
            echo " [warn] greetd initial_session command='$greetd_cmd' (expected /usr/local/bin/rice-session-launch) — dispatcher not wired?"
        end
    end

    if test "$current" = "$target"
        echo "Session already set to: $target"; return 0
    end

    # ── Gate: validate before touching anything ───────────────────────────
    echo "--> Validating: $target"
    # Missing compositor package can be installed right here (before the knob
    # is written); the structural checks below run again after installation.
    if not _ensure_pkgs $target $assume_yes $no_prompt (_compositor_pkg $target)
        echo " [abort] missing compositor package for '$target' — nothing was changed"
        return 1
    end
    if not test -f /usr/share/wayland-sessions/$target.desktop
        echo " [error] /usr/share/wayland-sessions/$target.desktop not found"; return 1
    end
    if test $target = umbriel
        if not command -q start-umbriel
            echo " [error] start-umbriel not found — install Umbriel first"; return 1
        end
        if not umbriel config validate
            echo " [error] Umbriel config invalid — aborting"; return 1
        end
    else if test $target = hyprland
        if not command -q start-hyprland
            echo " [error] start-hyprland not found — install Hyprland first"; return 1
        end
    end
    echo " [ok]"

    # ── Persist: single knob, read at session launch ──────────────────────
    echo "--> Setting compositor: $current → $target"
    sudo mkdir -p /etc/rice
    echo $target | sudo tee /etc/rice/compositor >/dev/null
    or begin; echo " [error] could not write /etc/rice/compositor"; return 1; end
    echo " [ok]"

    echo "==> Session set: $target (any 'Rice' login — autologin or greeter — lands in it)"
    if test "$no_prompt" = 0
        read -l -P "Log out now? [y/N] " confirm
        if contains -- "$confirm" y Y yes YES Yes
            if test -n "$HYPRLAND_INSTANCE_SIGNATURE"
                hyprctl dispatch 'hl.dsp.exit()'
            else if test -n "$UMBRIEL_SOCKET"
                noctalia msg session logout
            else
                loginctl terminate-session $XDG_SESSION_ID
            end
        end
    end
end

