.PHONY: stow
stow:
	stow aider bash git mutt nvim nanocoder tmux vim
	stow --no-folding agy
	stow --no-folding opencode

.PHONY: quadlets
quadlets:
	stow quadlets
