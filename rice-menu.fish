#!/usr/bin/env fish
# rice-menu — one rofi window for rices AND sessions.
# Dual-role file: invoked from a keybind → launches rofi;
# invoked BY rofi (ROFI_RETV set) → serves the script-mode protocol.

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

function _rice_menu_backend
    set -l tab $argv[1]      # 'list-rice' | 'list-session'... see dispatch below
    # On RETV=1, rofi passes the selected row; normalize:
    set -l selection
    test (count $argv) -ge 2; and set selection $argv[2]

    switch "$ROFI_RETV:$tab"
        case "0:list-rice"
            set -l rice_now (cat ~/.config/rice-switcher/active 2>/dev/null || echo none)
            for d in ~/.local/share/rices/*/
                test -d $d; or continue
                set -l name (basename $d)
                set -l desc (dasel query -i toml -o json 'metadata.description' < $d/manifest.toml 2>/dev/null \
                    | string trim -c '"')
                test -n "$desc"; or set desc "—"
                test "$name" = "$rice_now"; and echo "● $name  $desc"; or echo "  $name  $desc"
            end
            printf '\0prompt\x1f🍚 Rices\n'

        case "0:list-session"
            set -l sess_now (cat /etc/rice/compositor 2>/dev/null; or echo hyprland)
            for s in hyprland umbriel
                test "$s" = "$sess_now"; and echo "● $s  compositor"; or echo "  $s  compositor"
            end
            printf '\0prompt\x1f🌓 Session\n'

        case "1:list-rice"
            set -l name (string match -ar '\S+' (string replace -r '^● ' '' -- $selection))[1]
            test -n "$name"; or return 0
            nohup fish -c "
                source ~/.config/fish/functions/rice.fish
                rice switch $name
                notify-send '🍚 Rice' 'Switched to: $name'
            " >/dev/null 2>&1 &

        case "1:list-session"
            set -l name (string match -ar '\S+' (string replace -r '^● ' '' -- $selection))[1]
            test -n "$name"; or return 0
            nohup fish -c "
                source ~/.config/fish/functions/rice.fish
                rice session $name --no-prompt
                notify-send '🌓 Session' 'Compositor: $name (applies at next login)'
            " >/dev/null 2>&1 &
    end
    return 0
end

# Direct-execution entry point (rofi runs this file as a program)
if set -q ROFI_RETV
    _rice_menu_backend $argv
    exit 0
end
