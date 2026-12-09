#!/bin/sh
# Installs rex-extensions: the collection where Rex looks for it, each
# extension under its own name, every helper on PATH, and one line that loads
# the collection into init.lua.
#
# Asks nothing, and safe to run again after a `git pull`. Every change it makes
# to init.lua is undone if `rex config check` rejects the result.
#
#   ./install.sh                              # every extension
#   ./install.sh appearance rex-ladybird      # only these
#   ./install.sh --remove tui-launcher         # unlink it again
#   PREFIX=/usr/local ./install.sh            # somewhere else on PATH
#   REX_CONFIG=/path/to/init.lua ./install.sh # another account's config file
#
# The one load line stays valid through installs and removals, because it loads
# whatever is linked. Removal only touches symlinks this checkout's installer
# could have made: a directory, or a link that points somewhere else, is
# somebody's work and is refused.
#
# Installing refuses the same things, before it starts: every link it would make
# is checked first, and a destination that is a file, a directory, or a link
# into somewhere else stops the run before a link is made or the config is
# touched. A link it already made is left as it is. In both directions the
# remedy is the same: look at the file, then move it yourself.
#
# The config file is checked in that same pass. A file that already loads the
# collection -- in its own words, as a managed config does -- is left exactly
# as it is; one that does not, and cannot be written, is refused before a single
# link is made rather than failing halfway with a shell error.
#
# Every destination is passed to the checks and to the linking as an argument:
# there is no line-per-link text in between, so a path with a space, a tab or a
# newline in it is used whole. An extension is one directory in extensions/:
# `../elsewhere` is refused as a name rather than followed.
set -eu

here=$(cd -- "$(dirname -- "$0")" && pwd -P)
config_file="${REX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/rex/init.lua}"
config_dir=$(dirname -- "$config_file")
bindir="${PREFIX:-$HOME/.local}/bin"
extdir="$here/extensions"
line='require("rex-extensions").setup{}'
legacy_line='require("rex-ladybird").setup{}'

fail() {
    echo "rex-extensions: $*" >&2
    exit 1
}

# An extension name is one directory in extensions/, never a path: `..` and
# `a/b` are refused before either can become a destination.
check_name() {
    case "$1" in
        ""|.|..|*/*) fail "not an extension name: $1" ;;
    esac
}

every_extension() {
    for path in "$extdir"/*/; do
        [ -d "$path" ] && basename -- "$path"
    done
}

usage() {
    # The header above is the usage text; printing it from there keeps the two
    # in step when a flag is added.
    awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
}

require_python() {
    command -v python3 >/dev/null 2>&1 ||
        fail "the extension '$1' ships a python helper and python3 is not on PATH"
}

# 1. What this checkout is. Checked before anything is touched, in both
#    directions: an installer that guesses at the wrong directory removes links.
remove=0
case "${1:-}" in
    -h|--help)
        usage
        exit 0
        ;;
    --remove|-r)
        remove=1
        shift
        [ "$#" -gt 0 ] || fail "which extension? usage: ./install.sh --remove NAME [NAME...]"
        ;;
esac
[ -f "$here/init.lua" ] && [ -d "$extdir" ] || fail "$here does not look like a rex-extensions checkout"

# 2. Removing. No Rex on PATH and no config edit: the only question is whether
#    a link belongs to this checkout, and a directory or a link into somebody
#    else's work is not ours to delete.
if [ "$remove" = 1 ]; then
    removed=""
    for name in "$@"; do
        check_name "$name"
        link="$config_dir/$name"
        if [ -L "$link" ]; then
            target=$(readlink -- "$link")
            allowed=0
            case "$target" in
                "$extdir/$name"|"$extdir/$name"/*) allowed=1 ;;
            esac
            if [ "$name" = "rex-extensions" ] && [ "$target" = "$here" ]; then allowed=1; fi
            if [ "$allowed" = 1 ]; then
                rm -- "$link"
                echo "removed $link"
            else
                fail "$link points at $target, not at this checkout's $name. Leaving it alone"
            fi
        elif [ -e "$link" ]; then
            fail "$link is not a symlink, so this installer did not make it. Move it aside yourself"
        else
            echo "$link is not linked"
        fi
        for helper in "$bindir"/*; do
            [ -L "$helper" ] || continue
            case "$(readlink -- "$helper")" in
                "$extdir/$name/bin/"*)
                    rm -- "$helper"
                    echo "removed $helper"
                    ;;
            esac
        done
        removed="$removed $name"
    done
    if command -v rex >/dev/null 2>&1; then
        rex config reload >/dev/null 2>&1 ||
            echo "warning: rex config reload failed; run it by hand once Rex is running" >&2
    fi
    echo "done. removed:$removed"
    echo "$config_file is unchanged: the load line loads whatever is linked."
    exit 0
fi

# 3. What has to be there to install. Rex is not optional: without it these are
#    modules nothing loads. A missing browser build is only a warning, because a
#    pane opened before the build exists says so itself.
command -v rex >/dev/null 2>&1 ||
    fail "the rex command is not on PATH. See https://www.superlogical.com/rex/docs/installation"

# 3b. Which extensions, as directories. The list stays arguments from here to
#     the linking: no name is written down and read back, so no name is ever
#     recovered by splitting text.
if [ "$#" -eq 0 ]; then
    set --
    for path in "$extdir"/*/; do
        [ -d "$path" ] || continue
        set -- "$@" "${path%/}"
    done
    [ "$#" -gt 0 ] || fail "$extdir has no extensions in it"
else
    pending=$#
    while [ "$pending" -gt 0 ]; do
        name=$1
        shift
        pending=$((pending - 1))
        check_name "$name"
        [ -d "$extdir/$name" ] ||
            fail "no extension called '$name' (this checkout has: $(every_extension | tr '\n' ' '))"
        set -- "$@" "$extdir/$name"
    done
fi

installed=""
for dir in "$@"; do
    installed="$installed ${dir##*/}"
done

# 4. What this run would link, handed over as arguments. The checks below and
#    the linking that follows walk this same list, so a conflict cannot be
#    discovered after the earlier links are already in place. Nothing is
#    flattened into a line-per-link text file: a destination with a tab or a
#    newline in it arrives whole instead of splitting the record.
each_helper() {
    # $1 is called once per helper shipped by the extension directory in $2.
    cb=$1
    dir=$2
    [ -d "$dir/bin" ] || return 0
    for helper in "$dir/bin/"*; do
        [ -f "$helper" ] || continue
        "$cb" helper "$bindir/${helper##*/}" "$helper" "${dir##*/}"
    done
}

each_link() {
    # $1 is called with kind, destination, source and, for a helper, the
    # extension that ships it. The arguments after it are extension
    # directories. Modules first, then helpers, so the order is the same for
    # every pass.
    cb=$1
    shift
    "$cb" link "$config_dir/rex-extensions" "$here" ""
    for dir in "$@"; do
        [ -f "$dir/init.lua" ] || continue
        "$cb" link "$config_dir/${dir##*/}" "$dir" ""
    done
    for dir in "$@"; do
        each_helper "$cb" "$dir"
    done
}

# One destination, one link. The same extension named twice, two extensions
# shipping the same helper name, or an extension called rex-extensions put two
# links on one destination; all are cheaper to hear about before anything is
# made than to find half-linked.
link_count=0
count_link() {
    link_count=$((link_count + 1))
    return 0
}
each_link count_link "$@"

# The destination of link number $want lands in want_dest, and $clash is the
# first later link with that same destination. Only later ones count, so a pair
# is reported once.
link_index=0
probe_link() {
    link_index=$((link_index + 1))
    if [ "$link_index" = "$want" ]; then
        want_dest=$2
    elif [ "$link_index" -gt "$want" ] && [ "$2" = "$want_dest" ]; then
        clash=$2
    fi
    return 0
}

want=1
while [ "$want" -le "$link_count" ]; do
    link_index=0
    want_dest=
    clash=
    each_link probe_link "$@"
    [ -z "$clash" ] ||
        fail "$clash would be linked twice: two extensions ship the same helper name, an extension is named rex-extensions, or one is named twice. Rename one, then run this again"
    want=$((want + 1))
done

# 4b. The load line, before anything is linked. Writing it needs a writable
#     file and a directory a backup can be made in. A managed config is often a
#     read-only symlink into a store, and finding that out after the links are
#     in place is the half-install the checks around this one exist to prevent.
#
#     The wording is the config's own business: home-manager, chezmoi and a
#     person's own file each write their own line -- `pcall(require,
#     "rex-extensions")` rather than the installer's one -- and a second `setup`
#     call beside theirs would register every action twice. So a line that
#     requires the module by name counts as already loaded, whatever surrounds
#     it. A form this misses (a `require` split over two lines) is appended to,
#     which the writability check below still covers.
loads_collection() {
    grep -qE "require.*[\"']rex-extensions[\"']" "$config_file" 2>/dev/null
}

require_writable_config() {
    loads_collection && return 0
    if [ -e "$config_file" ] || [ -L "$config_file" ]; then
        [ -w "$config_file" ] ||
            fail "$config_file does not load the collection and is not writable. Add this line to it yourself, then run this again: $line"
    fi
    dir=$config_dir
    while [ ! -e "$dir" ] && [ "$dir" != "/" ]; do
        dir=$(dirname -- "$dir")
    done
    [ -w "$dir" ] ||
        fail "$dir is not writable, so $config_file cannot be created or replaced. Make it writable, or add this line to the file yourself: $line"
    return 0
}
require_writable_config

# Every destination is one of three things: nothing there, this installer's own
# link, or somebody else's work. The last one stops the run here, before a
# directory is made, a link is written or the config is touched, so a
# predictable conflict is a no-change outcome instead of a partial install. A
# link into a different checkout is somebody else's too: only the text this run
# would write counts as ours.
preflight_link() {
    kind=$1
    dest=$2
    src=$3
    owner=$4
    if [ "$kind" = helper ] && head -n 1 "$src" | grep -q python; then
        require_python "$owner"
    fi
    if [ -L "$dest" ]; then
        target=$(readlink -- "$dest")
        [ "$target" = "$src" ] ||
            fail "$dest points at $target, not at $src. Move it aside yourself, then run this again"
    elif [ -e "$dest" ]; then
        fail "$dest exists and is not a symlink this installer made. Move it aside yourself, then run this again"
    fi
    return 0
}
each_link preflight_link "$@"

# 5. Making them. A destination the check above found absent is linked and one
#    that was already this installer's link is left alone: nothing here forces
#    or unlinks, and no link is followed into a directory.
apply_link() {
    dest=$2
    src=$3
    if [ -L "$dest" ]; then
        echo "$dest is already linked"
        return 0
    fi
    ln -s -- "$src" "$dest"
    echo "linked $dest -> $src"
}
mkdir -p -- "$config_dir"
mkdir -p -- "$bindir"
each_link apply_link "$@"

if [ -d "$extdir/rex-ladybird" ] && [ -z "${LADYBIRD_BINARY:-}" ] && ! command -v ladybird >/dev/null 2>&1; then
    echo "rex-extensions: no ladybird on PATH and LADYBIRD_BINARY is unset. A pane needs a" >&2
    echo "                source build with terminal mode; set LADYBIRD_BINARY to its path." >&2
fi

# 6. Loading it. One line loads whatever is linked, so installing another
#    extension later does not touch the file again. A line written by the
#    single-extension installer is replaced, not left beside it: two setup calls
#    would register every action twice.
if loads_collection; then
    echo "$config_file already loads the collection"
else
    backup="$config_file.before-rex-extensions"
    if [ -f "$config_file" ]; then
        cp -- "$config_file" "$backup"
    fi
    if grep -qF -- "$legacy_line" "$config_file" 2>/dev/null; then
        # awk rather than sed: the line is the whole match, and the file has to
        # come back byte for byte if Rex rejects the result.
        awk -v old="$legacy_line" -v new="$line" \
            '$0 == old { print new; next } { print }' "$config_file" >"$config_file.tmp"
        mv -- "$config_file.tmp" "$config_file"
        replaced=1
    else
        printf '\n%s\n' "$line" >>"$config_file"
        replaced=0
    fi
    if rex config check "$config_file" >/dev/null 2>&1; then
        if [ "$replaced" = 1 ]; then
            echo "replaced the single-extension load line in $config_file"
        else
            echo "added $line to $config_file"
        fi
    else
        if [ -f "$backup" ]; then
            cp -- "$backup" "$config_file"
        else
            rm -f -- "$config_file"
        fi
        fail "$config_file is unchanged: rex config check rejected it with the collection loaded. Run: rex config check"
    fi
fi

# 7. Tell the running server, if there is one. Not an error when there is not:
#    the next start reads the file anyway.
rex config reload >/dev/null 2>&1 || echo "warning: rex config reload failed; run it by hand once Rex is running" >&2

case ":$PATH:" in
    *":$bindir:"*) ;;
    *) echo "Add $bindir to your PATH, for example: echo 'export PATH=\"$bindir:\$PATH\"' >> ~/.zshrc" ;;
esac
echo "done. installed:$installed"
