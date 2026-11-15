set shell := ["zsh", "-euo", "pipefail", "-c"]

export DEVELOPER_DIR := env_var_or_default("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")

whitelist := "system-status,display-brightness,display-resolution,cloudflare-r2,window-layouts"
products_dir := "build/DerivedData/Build/Products/Debug"
local_plugins_dir := "build/LocalPlugins"
install_plugins_dir := env_var("HOME") + "/Library/Application Support/MacTools Dev/Plugins/Installed"
installed_app := env_var("HOME") + "/Applications/MacTools Dev.app"

# Initialize LocalConfig.xcconfig if absent and run repository setup.
setup:
    make setup

# Generate Xcode project (6-plugin whitelist in main scheme) and build Debug app.
build:
    make build

# Run XCTest suite (pass filter='TestClassName' to scope).
test filter="":
    if [[ -n "{{filter}}" ]]; then make test TEST_FILTER="{{filter}}"; else make test; fi

# Build, sync only the 6 whitelisted plugins (quarantining all others), and install MacTools Dev.app.
install: build
    make stop-debug-app
    ./scripts/plugins/sync-debug-plugins.sh \
        --source-dir Plugins \
        --products-dir "{{products_dir}}" \
        --output-dir "{{local_plugins_dir}}" \
        --install-dir "{{install_plugins_dir}}" \
        --plugin "{{whitelist}}" \
        --prune-unlisted
    make generate-icon-gallery
    bundle_id=$(./scripts/validate-local-debug-config.sh LocalConfig.xcconfig --print-bundle-identifier); \
    ./scripts/install-debug-app.sh \
        "build/DerivedData/Build/Products/Debug/MacTools Dev.app" \
        "{{installed_app}}" \
        "$bundle_id"

# Build, install the slimmed app + 6 plugins, and launch MacTools Dev with local catalogs.
run: install
    plugin_catalog="file://$(pwd)/{{local_plugins_dir}}/catalog.dev.json"; \
    icon_catalog="file://$(pwd)/build/LocalIconGallery/catalog.dev.json"; \
    open -n --env "MACTOOLS_PLUGIN_CATALOG_URL=$plugin_catalog" --env "MACTOOLS_ICON_CATALOG_URL=$icon_catalog" -W "{{installed_app}}"
