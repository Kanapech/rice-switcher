#!/usr/bin/env fish
function rice-cycle
    set -l CONFIG_DIR ~/.config/rice-switcher
    set -l STATE_FILE $CONFIG_DIR/active

    source $CONFIG_DIR/config.fish
    if not set -q RICE_BASE
        set -gx RICE_BASE ~/.local/share/rices
    end
    source ~/.config/fish/functions/rice_switcher/rice.fish

    set -l current (test -f $STATE_FILE && cat $STATE_FILE || echo "none")

    # Get all rice names that can actually be switched to (skip rices whose
    # declared packages are not installed).
    set -l rices
    for dir in $RICE_BASE/*/
        set -l name (basename $dir)
        set -l missing (_missing_packages $name)
        if test (count $missing) -gt 0
            continue
        end
        set -a rices $name
    end

    if test (count $rices) -eq 0
        notify-send -u critical '🍚 Rice' 'No switchable rices (missing packages)' 2>/dev/null
        return 1
    end

    # Find current index (0 = current rice is not eligible / not in list)
    set -l idx 0
    for i in (seq (count $rices))
        if test "$rices[$i]" = "$current"
            set idx $i
            break
        end
    end

    # Cycle to next eligible (wrap around).
    set -l next_idx (math "($idx % "(count $rices)") + 1")
    set -l next_rice $rices[$next_idx]

    # Switch — non-blocking, notify based on the actual exit status
    nohup fish -c '
        source ~/.config/fish/functions/rice_switcher/rice.fish
        set -l cfg ~/.config/rice-switcher/config.fish
        test -f $cfg; and source $cfg
        if not set -q RICE_BASE
            set -gx RICE_BASE ~/.local/share/rices
        end
        set -l name $argv[1]
        if rice switch $name
            notify-send "🍚 Rice" "Switched to: $name" 2>/dev/null
        else
            notify-send -u critical "🍚 Rice" "Failed to switch to: $name (missing packages or validation errors)" 2>/dev/null
        end
    ' $next_rice >/dev/null 2>&1 &
end
