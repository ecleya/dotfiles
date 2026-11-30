#!/usr/bin/env zsh

source ./scripts/init
source ./scripts/brew
source ./scripts/app_store
source ./scripts/brew_cask
source ./scripts/preferences
source ./scripts/customizes

git clone https://github.com/ecleya/dotfiles.git ~/Projects/dotfiles

ln -s ~/Projects/dotfiles/home/.dotfiles/ ~/.dotfiles
ln -s ~/Projects/dotfiles/home/.gitconfig ~/.gitconfig
ln -s ~/Projects/dotfiles/home/.gitignore ~/.gitignore
ln -s ~/Projects/dotfiles/home/.hammerspoon ~/.hammerspoon
ln -s ~/Projects/dotfiles/home/.zshrc ~/.zshrc

cp -R ~/Projects/dotfiles/home/Library/ ~/Library/

mkdir -p ~/Projects
ln -s ~/Projects/dotfiles/apps/vscode ~/Library/Application\ Support/Code/User

mkdir -p ~/.config
ln -s ~/Projects/dotfiles/apps/karabiner ~/.config/karabiner

mkdir -p ~/.config/ghostty
ln -s ~/Projects/dotfiles/apps/ghostty/config ~/.config/ghostty/config
ln -s ~/Projects/dotfiles/apps/starship/starship.toml ~/.config/starship.toml


mkdir -p ~/.config
ln -s ~/Projects/dotfiles/apps/yazi ~/.config/yazi
command -v ya >/dev/null && ya pkg install

# Done
echo "Done. Note that some of these changes require a logout/restart to take effect."
