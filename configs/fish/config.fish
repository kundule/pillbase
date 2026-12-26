# The pillbase command lives here. --path leaves your own fish_add_path settings alone.
fish_add_path --path $HOME/.local/bin

zoxide init fish | source

abbr -a ff fastfetch

function fish_greeting
    ~/.config/fish/torii-greeting.sh
end

# Machine or personal additions go in conf.d/local.fish (not tracked).
