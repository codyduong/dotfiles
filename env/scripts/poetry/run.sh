# uv owns Python, so uv installs poetry as a tool into its bin directory. Installing another version replaces it.
set -eu
poetry=2.5.2
mise exec -- uv tool install "poetry==$poetry"
