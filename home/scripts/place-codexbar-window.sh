# Move the CodexBar window that just opened to the top right of its workspace,
# under the tray. Sway positions a window by its left edge and the app's three
# windows differ in width, so the position has to be computed.
#
# The window rule that starts this runs before Sway focuses the new window.
for _ in $(seq 20); do
    placement=$(swaymsg -t get_tree | jq -r '
        [ .. | objects | select(.type? == "workspace") | . as $workspace
          | .floating_nodes[]?
          | select(.app_id? == "com.steipete.CodexBar" and .focused)
          # A workspace rectangle ends where tiled windows do, gaps included.
          | "\(.id) \($workspace.rect.x + $workspace.rect.width - .rect.width) \($workspace.rect.y)"
        ] | first // empty')
    if [[ -n $placement ]]; then
        read -r id x y <<< "$placement"
        exec swaymsg "[con_id=$id] move absolute position $x $y"
    fi
    sleep 0.05
done
