# Idempotent. exit 3010 = reboot needed. Runs after packages, tools and dotfiles, with the `mise exec` PATH,
# so oh-my-posh is already there (the ordering bug install.ps1 had).
oh-my-posh font install Meslo
