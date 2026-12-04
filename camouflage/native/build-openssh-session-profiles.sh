#!/bin/sh
# Build the optional server-side presentations from a prepared Debian OpenSSH tree.
set -eu
reviewed_version='1:10.0p1-7+deb13u4'
PROFILE_KEX_SHA256='d9ac37e6d3673850ae4c77e42330be286e89f3d594b6010627c9be467db6fbf0'
if [ "$#" -eq 1 ] && [ "$1" = --print-source-lock ]; then
    printf '%s\t%s\n' "$reviewed_version" "$PROFILE_KEX_SHA256"
    exit 0
fi
PROFILE_SOURCE_VERSION=$reviewed_version
if [ "$#" -eq 4 ] && [ "$1" = --ci-candidate ]; then
    # The CI caller gets this version from the authenticated Debian packages.
    # Even in candidate mode, the reviewed kex.c digest is mandatory.
    PROFILE_SOURCE_VERSION=$2
    shift 2
fi
export PROFILE_SOURCE_VERSION PROFILE_KEX_SHA256
if [ "$#" -ne 2 ]; then
    echo "Usage: $0 PREPARED_OPENSSH_BUILD NEW_OUTPUT_DIRECTORY" >&2
    exit 2
fi
build=$(realpath -e -- "$1")
dest=$(realpath -m -s -- "$2")
if [ -e "$dest" ] || [ -L "$dest" ]; then
    echo "Output already exists: $dest" >&2
    exit 1
fi
if [ ! -f "$build/Makefile" ] || [ ! -x "$build/sshd-session" ]; then
    echo "Build Debian openssh-server (including sshd-session) first" >&2
    exit 1
fi

umask 077
PROFILE_PATCH=$(realpath -e -- "$(dirname -- "$0")/openssh-session-ident.patch")
PROFILE_WORK=$(mktemp -d -- "$(dirname -- "$dest")/.openssh-profile.XXXXXXXX")
export PROFILE_PATCH PROFILE_WORK
trap 'rm -rf -- "$PROFILE_WORK"' EXIT
trap 'exit 1' HUP INT TERM
mkdir "$PROFILE_WORK/out"

# Reuse the exact session objects, compiler flags and libraries from this build.
# The replacement kex object is linked before libssh.a, whose ordinary kex.o
# therefore stays in the archive. All new objects live outside the input build.
make --no-print-directory -s -o Makefile -C "$build" -f Makefile -f - profile-sessions <<'MAKE'
.PHONY: profile-sessions
profile-sessions:
	@test "$$(dpkg-parsechangelog -l "$(srcdir)/debian/changelog" -SVersion)" = "$$PROFILE_SOURCE_VERSION" || { echo "This helper requires Debian openssh $$PROFILE_SOURCE_VERSION" >&2; exit 1; }
	@cd "$(srcdir)" && printf '%s  kex.c\n' "$$PROFILE_KEX_SHA256" | sha256sum --check --status || { echo 'Unexpected Debian kex.c source' >&2; exit 1; }
	@patch --batch --fuzz=0 --silent -o "$$PROFILE_WORK/kex.c" "$(srcdir)/kex.c" "$$PROFILE_PATCH"
	@set -e; for software in SSHTroll sshesame; do \
		name=$$(printf '%s' "$$software" | tr '[:upper:]' '[:lower:]'); \
		$(CC) $(CFLAGS) $(CPPFLAGS) "-ffile-prefix-map=$$PROFILE_WORK=." "-DSSHD_SERVER_SOFTWARE=\"$$software\"" -c "$$PROFILE_WORK/kex.c" -o "$$PROFILE_WORK/kex.o"; \
		$(LD) -o "$$PROFILE_WORK/out/sshd-session-$$name" $(SSHD_SESSION_OBJS) "$$PROFILE_WORK/kex.o" $(LDFLAGS) -lssh -lopenbsd-compat $(SSHDLIBS) $(LIBS) $(GSSLIBS) $(K5LIBS) $(CHANNELLIBS) $(LIBWTMPDB); \
	done
MAKE
for session in sshd-session-sshtroll sshd-session-sshesame; do
    binary="$PROFILE_WORK/out/$session"
    if [ ! -f "$binary" ] || [ ! -s "$binary" ] || [ ! -x "$binary" ]; then
        echo "Build did not produce $session" >&2
        exit 1
    fi
done
mv -T --no-clobber -- "$PROFILE_WORK/out" "$dest"
if [ -d "$PROFILE_WORK/out" ]; then
    echo "Output already exists: $dest" >&2
    exit 1
fi
