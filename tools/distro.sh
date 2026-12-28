# Package manager helpers, sourced by setup.sh, onboard.sh, tools/install-tree.sh and
# tools/selinux-fix.sh (not run on its own):
#
#   . tools/distro.sh
#   pkg_install git python3 ...   install packages, named as below, with this system's tool
#   pkg_hint certbot              the command that would, for messages
#
# Works with apt (Debian, Ubuntu), dnf or yum (Fedora, RHEL and its rebuilds), pacman
# (Arch) and zypper (openSUSE). PKG is the one found here, or empty for none of them.
# Packages are named once here, and mapped to each system's own names:
#   git nginx fcgiwrap cgit mktorrent python3 curl ca-certificates bash-completion
#   pygments, markdown  (Python's Pygments and Python-Markdown, for cgit's filters)
#   transmission  (the daemon and transmission-remote)
#   certbot       (with its nginx plugin)
#   certbot-cloudflare  (certbot's Cloudflare DNS plugin)
#   semanage      (SELinux tools: semanage, audit2allow)

PKG=""
for _p in apt-get dnf yum pacman zypper; do
    if command -v "$_p" >/dev/null 2>&1; then PKG=$_p; break; fi
done
unset _p
PKG_REFRESHED=0

# pkg_names <name>: this system's package names for one of the names above
pkg_names() {
    case "$PKG:$1" in
        dnf:git|yum:git|zypper:git) echo git-core ;;
        pacman:python3) echo python ;;
        pacman:pygments) echo python-pygments ;;
        pacman:markdown) echo python-markdown ;;
        zypper:pygments) echo python3-Pygments ;;
        zypper:markdown) echo python3-Markdown ;;
        *:pygments) echo python3-pygments ;;
        *:markdown) echo python3-markdown ;;
        apt-get:transmission|dnf:transmission|yum:transmission) echo transmission-daemon transmission-cli ;;
        pacman:transmission) echo transmission-cli ;;
        zypper:transmission) echo transmission-daemon transmission ;;
        pacman:certbot) echo certbot certbot-nginx ;;
        zypper:certbot) echo python3-certbot python3-certbot-nginx ;;
        *:certbot) echo certbot python3-certbot-nginx ;;
        pacman:certbot-cloudflare) echo certbot-dns-cloudflare ;;
        *:certbot-cloudflare) echo python3-certbot-dns-cloudflare ;;
        pacman:semanage) echo "" ;;   # Arch has no SELinux packages in its own repos
        *:semanage) echo policycoreutils-python-utils ;;
        *) echo "$1" ;;
    esac
}

# pkg_install <name>...: install them (names as above); already installed ones are kept
pkg_install() {
    local n pkgs=()
    for n in "$@"; do
        # shellcheck disable=SC2207
        pkgs+=($(pkg_names "$n"))
    done
    [ ${#pkgs[@]} -gt 0 ] || return 0
    case "$PKG" in
        apt-get)
            [ "$PKG_REFRESHED" = 1 ] || apt-get update -q
            PKG_REFRESHED=1
            DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends "${pkgs[@]}" ;;
        dnf) dnf install -y --setopt=install_weak_deps=False "${pkgs[@]}" ;;
        yum) yum install -y "${pkgs[@]}" ;;
        pacman)
            # Arch supports only whole-system upgrades: the first install brings the
            # system up to date with it (pacman -Syu), so new packages match what's there
            if [ "$PKG_REFRESHED" = 1 ]; then pacman -S --needed --noconfirm "${pkgs[@]}"
            else pacman -Syu --needed --noconfirm "${pkgs[@]}"; fi
            PKG_REFRESHED=1 ;;
        zypper) zypper --non-interactive install --no-recommends "${pkgs[@]}" ;;
        *)
            echo "ERROR: no package manager this script knows (apt, dnf, yum, pacman, zypper)."
            echo "       Install these yourself, then run it again: ${pkgs[*]}"
            return 1 ;;
    esac
}

# pkg_hint <name>...: the install command, for messages that tell you what to run
pkg_hint() {
    local n pkgs=()
    for n in "$@"; do
        # shellcheck disable=SC2207
        pkgs+=($(pkg_names "$n"))
    done
    case "$PKG" in
        apt-get) echo "apt install ${pkgs[*]}" ;;
        dnf|yum) echo "$PKG install ${pkgs[*]}" ;;
        pacman) echo "pacman -S ${pkgs[*]}" ;;
        zypper) echo "zypper install ${pkgs[*]}" ;;
        *) echo "install ${pkgs[*]}" ;;
    esac
}
