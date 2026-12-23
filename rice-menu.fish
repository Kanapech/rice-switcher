#!/usr/bin/env fish
# rice-menu — one rofi window for rices AND sessions.
# Dual-role file: invoked from a keybind → launches rofi;
# invoked BY rofi (ROFI_RETV set) → serves the script-mode protocol.

# Load rice-switcher helpers and config (RICE_BASE, _get_packages, ...)
set -l _rs_cfg ~/.config/rice-switcher/config.fish
test -f $_rs_cfg; and source $_rs_cfg
if not set -q RICE_BASE
    set -gx RICE_BASE ~/.local/share/rices
end
source ~/.config/fish/functions/rice_switcher/rice.fish

function rice-menu
    if set -q ROFI_RETV
        _rice_menu_backend $argv
        return
    end

    set -l self (functions --details rice-menu)
    if not test -x "$self"
        notify-send "rice-menu" "$self not executable (chezmoi executable_ prefix?)"
        return 1
    end
    # Two tabs on one backend file; trailing arg selects the list.
    # '-modes' takes Name:<command>; everything after the ':' is one command,
    # so "fish -c" style quoting would work too — but a direct exec with an
    # explicit arg avoids interpreter quoting entirely.
    rofi -show Rice \
        -modes "Rice:$self list-rice,Session:$self list-session"
end

function _rice_menu_pick_name
    set -l text (string replace -r '^● ' '' -- "$argv[1]")
    set -l tokens (string match -ar '\S+' -- $text)
    test (count $tokens) -ge 1; and echo $tokens[1]
end

# Second rofi page shown when the selected rice/session needs packages.
# Selecting "Install & switch" encodes action/name in the row itself; no
# state file is needed between rofi backend invocations.
function _rice_menu_missing_page
    set -l action $argv[1]
    set -l name $argv[2]
    set -l missing $argv[3..]
    set -l missing_str (string join ' ' -- $missing)
    printf '\0prompt\x1fMissing: %s\n' "$missing_str"
    printf '\0message\x1fInstall missing packages for %s? Runs in a terminal.\n' "$name"
    printf 'Install & switch: %s\n' "$name"
    printf 'Cancel\n'
end

function _rice_menu_terminal_install
    set -l action $argv[1]
    set -l name $argv[2]
    set -l term_cmd
    if command -q kitty
        set term_cmd kitty fish
    else if command -q alacritty
        set term_cmd alacritty -e fish
    else if command -q foot
        set term_cmd foot fish
    else
        notify-send -u critical "🍚 Rice" "No terminal found (need kitty, alacritty, or foot)"
        return 1
    end

    # Run inside the terminal window: installs via `rice ... --yes`, notifies
    # on exit, and keeps the window open on failure so errors are visible.
    set -l script '
source ~/.config/fish/functions/rice_switcher/rice.fish
set -l cfg ~/.config/rice-switcher/config.fish
test -f $cfg; and source $cfg
if not set -q RICE_BASE
    set -gx RICE_BASE ~/.local/share/rices
end
set -l action $argv[1]
set -l name $argv[2]
switch $action
    case switch
        rice switch --yes $name
        set -l rc $status
        if test $rc -eq 0
            notify-send "🍚 Rice" "Switched to: $name" 2>/dev/null
        else
            notify-send -u critical "🍚 Rice" "Failed to switch to: $name (package install or validation failed)" 2>/dev/null
            echo
            read -l -P "Press Enter to close..." _wait
        end
        exit $rc
    case session
        rice session --yes --no-prompt $name
        set -l rc $status
        if test $rc -eq 0
            notify-send "🌓 Session" "Compositor: $name (applies at next login)" 2>/dev/null
        else
            notify-send -u critical "🌓 Session" "Failed to set compositor: $name (package install or validation failed)" 2>/dev/null
            echo
            read -l -P "Press Enter to close..." _wait
        end
        exit $rc
end
'
    nohup $term_cmd -c $script $action $name >/dev/null 2>&1 &
    disown
end

# Detached switch/session when all packages are already installed.
# Notifications reflect the actual exit status instead of assuming success.
function _rice_menu_detached
    set -l action $argv[1]
    set -l name $argv[2]
    set -l script '
source ~/.config/fish/functions/rice_switcher/rice.fish
set -l cfg ~/.config/rice-switcher/config.fish
test -f $cfg; and source $cfg
if not set -q RICE_BASE
    set -gx RICE_BASE ~/.local/share/rices
end
set -l action $argv[1]
set -l name $argv[2]
switch $action
    case switch
        if rice switch $name
            notify-send "🍚 Rice" "Switched to: $name" 2>/dev/null
        else
            notify-send -u critical "🍚 Rice" "Failed to switch to: $name (missing packages or validation errors)" 2>/dev/null
        end
    case session
        if rice session $name --no-prompt
            notify-send "🌓 Session" "Compositor: $name (applies at next login)" 2>/dev/null
        else
            notify-send -u critical "🌓 Session" "Failed to set compositor: $name" 2>/dev/null
        end
end
'
    nohup fish -c $script $action $name >/dev/null 2>&1 &
    disown
end

function _rice_menu_backend
    set -l tab $argv[1]      # 'list-rice' | 'list-session'... see dispatch below
    # On RETV=1, rofi passes the selected row; normalize:
    set -l selection
    test (count $argv) -ge 2; and set selection $argv[2]

    switch "$ROFI_RETV:$tab"
        case "0:list-rice"
            set -l rice_now (_active_rice)
            for d in $RICE_BASE/*/
                test -d $d; or continue
                set -l name (basename $d)
                set -l desc (dasel query -i toml -o json 'metadata.description' < $d/manifest.toml 2>/dev/null \
                    | string trim -c '"')
                test -n "$desc"; or set desc "—"
                test "$name" = "$rice_now"; and echo "● $name  $desc"; or echo "  $name  $desc"
            end
            printf '\0prompt\x1f🍚 Rices\n'

        case "0:list-session"
            set -l sess_now (cat /etc/rice/compositor 2>/dev/null)
            test -n "$sess_now"; or set sess_now hyprland
            for s in hyprland umbriel
                set -l note ""
                set -l pkg (_compositor_pkg $s)
                set -l missing (_missing_pkgs $pkg)
                test (count $missing) -gt 0; and set note "  (not installed)"
                test "$s" = "$sess_now"; and echo "● $s  compositor$note"; or echo "  $s  compositor$note"
            end
            printf '\0prompt\x1f🌓 Session\n'

        case "1:list-rice"
            # Second-stage confirmation page selection
            if test "$selection" = "Cancel"
                return 0
            end
            if string match -q 'Install & switch: *' -- "$selection"
                set -l name (string replace -r '^Install & switch: ' '' -- "$selection")
                _rice_menu_terminal_install switch $name
                return 0
            end

            set -l name (_rice_menu_pick_name "$selection")
            test -n "$name"; or return 0
            if not _rice_exists $name
                notify-send -u critical "🍚 Rice" "Rice not found: $name"
                return 0
            end
            set -l missing (_missing_packages $name)
            if test (count $missing) -gt 0
                _rice_menu_missing_page switch $name $missing
                return 0
            end
            _rice_menu_detached switch $name

        case "1:list-session"
            if test "$selection" = "Cancel"
                return 0
            end
            if string match -q 'Install & switch: *' -- "$selection"
                set -l name (string replace -r '^Install & switch: ' '' -- "$selection")
                _rice_menu_terminal_install session $name
                return 0
            end

            set -l name (_rice_menu_pick_name "$selection")
            test -n "$name"; or return 0
            if not contains -- $name hyprland umbriel
                return 0
            end
            set -l missing (_missing_pkgs (_compositor_pkg $name))
            if test (count $missing) -gt 0
                _rice_menu_missing_page session $name $missing
                return 0
            end
            _rice_menu_detached session $name
    end
    return 0
end

# Direct-execution entry point (rofi runs this file as a program)
if set -q ROFI_RETV
    _rice_menu_backend $argv
    exit 0
end
