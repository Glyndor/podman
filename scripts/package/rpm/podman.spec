# Podman with its network stack, built from the upstream releases.
#
# This spec packages a tree that scripts/package/build-payload.sh already built from the
# verified upstream tags, so it compiles nothing and fetches nothing: the install section
# copies the tree. scripts/package/rpm/build-rpm.sh passes every gl_* value on the command
# line; a build without one fails here instead of producing a package that says something else.
#
# What it says to the package manager is the contract of this repository
# (docs/packages.md): the epoch of the distribution's own Podman, so that it replaces
# that one, and the Provides and Obsoletes that make it replace the packages the .deb also
# replaces.

%global debug_package %{nil}
%global _build_id_links none
# The tree is stripped and its man pages are plain files: the brp scripts would compress,
# strip and rewrite what the payload already settled, and a rewritten man page link breaks
# the file list.
%global __os_install_post %{nil}

%{!?gl_epoch:%{error:gl_epoch is not set}}
%{!?gl_version:%{error:gl_version is not set}}
%{!?gl_release:%{error:gl_release is not set}}
%{!?gl_id:%{error:gl_id is not set}}
%{!?gl_family:%{error:gl_family is not set}}
%{!?gl_payload:%{error:gl_payload is not set}}
%{!?gl_netavark:%{error:gl_netavark is not set}}
%{!?gl_aardvark:%{error:gl_aardvark is not set}}
%{!?gl_nv_epoch:%{error:gl_nv_epoch is not set}}
%{!?gl_cc_epoch:%{error:gl_cc_epoch is not set}}
%{!?gl_cc_version:%{error:gl_cc_version is not set}}
%{!?gl_passt_min:%{error:gl_passt_min is not set}}

Name:           podman
Epoch:          %{gl_epoch}
Version:        %{gl_version}
Release:        %{gl_release}.glyndor.%{gl_id}
Summary:        Podman with its network stack, built from the upstream releases
License:        Apache-2.0 AND BSD-2-Clause AND BSD-3-Clause AND ISC AND MIT AND MPL-2.0
URL:            https://podman.io
Vendor:         Glyndor
Packager:       Glyndor <noreply@glyndor.net>
ExclusiveArch:  x86_64 aarch64

Requires:       catatonit
Requires:       conmon >= 2.1.7
Requires:       crun >= 1.21
Requires:       passt >= %{gl_passt_min}
Requires:       nftables
Requires:       (container-selinux if selinux-policy)
%if "%{gl_family}" == "suse"
Recommends:     shadow
%else
Recommends:     shadow-utils
%endif

# What this package carries and the distribution's packages it replaces. Unversioned
# Obsoletes: a later build of any of them by the distribution is not installed beside this
# one. The epochs are the ones the distribution uses for each name, so that what depends
# on them keeps being satisfied.
Provides:       podman-remote = %{epoch}:%{version}-%{release}
Obsoletes:      podman-remote
Provides:       podman-quadlet = %{epoch}:%{version}-%{release}
Obsoletes:      podman-quadlet
Provides:       podman-manpages = %{epoch}:%{version}-%{release}
# Two packages of the distribution that require podman at an exact version, which would stop
# the update of a host that has them. They are cheaper to replace than to rebuild.
Obsoletes:      podman-machine
Obsoletes:      podman-tests
%if "%{gl_id}" == "el9"
# What the distribution's podman provides on EL 9 beyond its own name.
Provides:       podman-catatonit = %{epoch}:%{version}-%{release}
Provides:       podman-podmansh = %{epoch}:%{version}-%{release}
Provides:       podman-shell = %{epoch}:%{version}-%{release}
Provides:       podmansh = %{epoch}:%{version}-%{release}
%endif
Provides:       netavark = %{gl_nv_epoch}:%{gl_netavark}-%{release}
Obsoletes:      netavark
Provides:       aardvark-dns = %{gl_nv_epoch}:%{gl_aardvark}-%{release}
Obsoletes:      aardvark-dns
Provides:       container-network-stack = 2
%if "%{gl_family}" == "suse"
Provides:       libcontainers-common = %{gl_cc_epoch}:%{gl_cc_version}-%{release}
Obsoletes:      libcontainers-common
Provides:       libcontainers-image = %{gl_cc_version}
Obsoletes:      libcontainers-image
Provides:       libcontainers-storage = %{gl_cc_version}
Obsoletes:      libcontainers-storage
Provides:       libcontainers-policy = %{gl_cc_version}
Obsoletes:      libcontainers-policy
# The policy.json of /usr/share/containers is a package of its own on openSUSE, which libsolv does not remove
# for the Obsoletes above (it matches package names): measured on Tumbleweed on 2026-11-23, the update stopped on
# "File /usr/share/containers/policy.json conflicts with libcontainers-default-policy". Leap 16.1 has it too,
# and a second one, libcontainers-openSUSE-policy.
Provides:       libcontainers-default-policy = %{gl_cc_version}
Obsoletes:      libcontainers-default-policy
Obsoletes:      libcontainers-openSUSE-policy
Provides:       registries-conf = %{gl_cc_version}
Obsoletes:      registries-conf
%else
Provides:       containers-common = %{gl_cc_epoch}:%{gl_cc_version}-%{release}
Obsoletes:      containers-common
Provides:       containers-common-extra = %{gl_cc_epoch}:%{gl_cc_version}-%{release}
Obsoletes:      containers-common-extra
Provides:       skopeo-containers = %{gl_cc_epoch}:%{gl_cc_version}-%{release}
Obsoletes:      skopeo-containers
%endif

%description
Daemonless container engine, packaged from the signed upstream tags of Podman, netavark and
aardvark-dns, with the containers-common configuration it asks for. The network components
and that configuration replace the older copies the distributions ship.

# What the administrator wrote in /etc/containers belongs to the administrator, and this package puts no file
# there. The packages it replaces own some of them, and removing a package takes its files with it. Measured on
# 2026-11-23: on Fedora 45 and EL 10 the package owns containers.conf and storage.conf as %ghost files, and
# erasing it removes whatever is there, which includes what an administrator wrote; EL 9 and Amazon Linux 2023
# save an edited %config file as .rpmsave, and delete a plain one. Podman then falls back to
# /usr/share/containers, the default and not the policy the administrator chose. So, when this is the first
# Glyndor podman on the machine, each file of /etc/containers that a package owns and that is either marked
# %ghost or reported changed by rpm -V (the digest flag, or the link flag on a link) is copied before the transaction
# starts and put back after it, only where nothing is.
#
# The copies of one transaction live in /var/lib/glyndor/podman/pending.<boot>.<pid>.<start time>, named after the
# process that runs the transaction: $PPID, or zypper (ZYPP_IS_RUNNING, only when it is the parent of $PPID), which
# runs the posttrans from another rpm process than the pretrans (measured on 2026-12-08 on Leap 16.1 and Tumbleweed). The posttrans reads only the
# directory of its own transaction, moves it to saved.XXXXXX/config and puts files back from there; it deletes no
# copy. Every component of the state path has to be a directory of root that nobody else can write. A copy that
# cannot be made fails the pretrans, after the others were tried. rpm, zypper, and dnf updating an installed podman
# then leave the old packages in place; dnf installing podman where there was none skips it and still removes the
# packages it obsoletes (measured on 2026-12-08).
#
# A link is copied as a link, and a linked directory is not entered. A file is put back from inside its directory,
# held by cd, with a hard link that fails if the name exists. rpm output is compared with file names literally.
%pretrans -p /bin/sh
d=/etc/containers
s=/var/lib/glyndor/podman
umask 077
a=$PPID
if { read -r st < "/proc/$PPID/stat"; } 2> /dev/null; then
	# shellcheck disable=SC2086
	set -- ${st##*) }
	[ "${ZYPP_IS_RUNNING-}" != "$2" ] || a=$2
fi
key=
if { read -r boot < /proc/sys/kernel/random/boot_id && read -r st < "/proc/$a/stat"; } 2> /dev/null; then
	# The fields after the command name, split on purpose: the 20th is the start time.
	# shellcheck disable=SC2086
	set -- ${st##*) }
	key=$boot.$a.${20}
fi
kept=$s/pending.$key
state() {
	for p in "${s%%/*/*/*}" "${s%%/*/*}" "${s%%/*}" "$s"; do
		[ -e "$p" ] || [ -L "$p" ] || mkdir -m 755 "$p" || return 1
		case $(stat -c '%%u %%A' "$p") in "$(id -u) d"????-??-*) ;; *) return 1 ;; esac
	done
}
# The same process may run a second transaction: what its first one left is not this one's.
if [ -n "$key" ] && { [ -e "$kept" ] || [ -L "$kept" ]; }; then
	{ state && r=$(mktemp -d "$s/saved.XXXXXX") && mv -T "$kept" "$r/config"; } || {
		echo "podman: could not move $kept away; refusing the replacement" >&2
		exit 1
	}
fi
failed=
if ! rpm -q --qf '%%{VENDOR}\n' podman 2> /dev/null | grep -qx Glyndor; then
	[ ! -L "$d" ] || echo "podman: $d is a link, nothing under it is set aside" >&2
	made=
	# A glob and not find: the minimal images of Amazon Linux, Leap and Tumbleweed have no findutils, a scriptlet that
	# used it saved nothing there without a word (measured on 2026-11-24 on Leap 16.1: registries.conf and policy.json
	# were left as .rpmsave and the update lost what the administrator wrote). Three levels cover what
	# /etc/containers holds (registries.conf.d, certs.d/<host>, oci/hooks.d).
	for f in "$d"/* "$d"/*/* "$d"/*/*/*; do
		p=${f%%/*}
		while [ "$p" != "$d" ] && [ ! -L "$p" ]; do p=${p%%/*}; done
		[ ! -L "$p" ] || continue
		[ ! -L "$f" ] || [ ! -d "$f" ] || echo "podman: $f is a link, nothing under it is set aside" >&2
		[ -f "$f" ] || [ -L "$f" ] || continue
		rpm -qf "$f" > /dev/null 2>&1 || continue
		# A line of rpm -V is nine result flags, two spaces, the attribute letter, a space and the name. The third
		# flag is a changed digest, the fifth a changed link.
		if rpm -Vf "$f" 2> /dev/null | (
				while IFS= read -r line; do
					case $line in
						??5??????'  '?' '"$f") exit 0 ;;
						????L????'  '?' '"$f") [ ! -L "$f" ] || exit 0 ;;
					esac
				done
				exit 1
			) || rpm -qf --qf '[%%{FILEFLAGS:fflags}:%%{FILENAMES}\n]' "$f" 2> /dev/null | (
				while IFS= read -r line; do
					flags=${line%%:"$f"}
					[ "$flags" != "$line" ] || continue
					case $flags in *[:/]*) ;; *g*) exit 0 ;; esac
				done
				exit 1
			); then
			to=$kept/${f#"$d"/}
			[ -n "$made" ] || { [ -n "$key" ] && state && mkdir "$kept" && made=1; }
			if [ -z "$made" ] || ! mkdir -p "${to%%/*}" || ! cp -pPT "$f" "$to"; then
				[ -z "$made" ] || rm -f "$to"
				echo "podman: could not set aside $f" >&2
				failed=1
			fi
		fi
	done
fi
if [ -n "$failed" ]; then
	echo "podman: refusing the replacement; any copy already made is in $kept" >&2
	exit 1
fi
exit 0

%posttrans -p /bin/sh
d=/etc/containers
s=/var/lib/glyndor/podman
umask 022
a=$PPID
if { read -r st < "/proc/$PPID/stat"; } 2> /dev/null; then
	# shellcheck disable=SC2086
	set -- ${st##*) }
	[ "${ZYPP_IS_RUNNING-}" != "$2" ] || a=$2
fi
key=
if { read -r boot < /proc/sys/kernel/random/boot_id && read -r st < "/proc/$a/stat"; } 2> /dev/null; then
	# The fields after the command name, split on purpose: the 20th is the start time.
	# shellcheck disable=SC2086
	set -- ${st##*) }
	key=$boot.$a.${20}
fi
kept=$s/pending.$key
state() {
	for p in "${s%%/*/*/*}" "${s%%/*/*}" "${s%%/*}" "$s"; do
		case $(stat -c '%%u %%A' "$p") in "$(id -u) d"????-??-*) ;; *) return 1 ;; esac
	done
}
enter() { # <directory> <its real path>
	cd -P "$1" && [ "$(pwd -P)" = "$2" ] &&
		case $(stat -c '%%u %%A' .) in "$(id -u) d"????-??-*) ;; *) false ;; esac
}
put() ( # <copy> <name under $d>
	enter "$d" "$d" || exit 1
	here=$d
	n=$2
	while [ "$n" != "${n#*/}" ]; do
		c=${n%%%%/*}
		n=${n#*/}
		here=$here/$c
		[ -d "./$c" ] || mkdir "./$c" || exit 1
		enter "./$c" "$here" || exit 1
	done
	t=$(mktemp -d ./.glyndor.XXXXXX) || exit 1
	cp -pPT "$1" "$t/f" && ln -PT "$t/f" "./$n"
	rc=$?
	rm -f "$t/f"
	rmdir "$t"
	exit "$rc"
)
if [ -n "$key" ] && { [ -e "$kept" ] || [ -L "$kept" ]; }; then
	if state && [ -d "$kept" ] && [ ! -L "$kept" ] && r=$(mktemp -d "$s/saved.XXXXXX") && mv -T "$kept" "$r/config"; then
		for c in "$r"/config/* "$r"/config/*/* "$r"/config/*/*/*; do
			# A saved link may lead to a directory from here: what the glob finds behind it is not a copy.
			p=${c%%/*}
			while [ "$p" != "$r/config" ] && [ ! -L "$p" ]; do p=${p%%/*}; done
			[ ! -L "$p" ] || continue
			[ -f "$c" ] || [ -L "$c" ] || continue
			f=$d/${c#"$r/config/"}
			{ [ ! -e "$f" ] && [ ! -L "$f" ]; } || continue
			if put "$c" "${c#"$r/config/"}"; then
				echo "podman: kept your $f, which a package that podman replaces had" >&2
			else
				echo "podman: could not put back $f; your copy is $c" >&2
			fi
		done
		echo "podman: the copies set aside stay in $r/config" >&2
	else
		echo "podman: $kept was not used, nothing was put back" >&2
	fi
fi
exit 0

%package docker
Summary:        Emulate the Docker CLI using Podman
BuildArch:      noarch
Requires:       podman = %{epoch}:%{version}-%{release}
Conflicts:      docker
Conflicts:      docker-latest
Conflicts:      docker-ce
Conflicts:      docker-ee
Conflicts:      moby-engine

%description docker
A script named docker that runs Podman commands, and the links between the docker and podman
man pages.

%package -n podmansh
Summary:        Confined login and user shell using Podman
BuildArch:      noarch
Requires:       podman = %{epoch}:%{version}-%{release}
Provides:       podman-shell = %{epoch}:%{version}-%{release}
Provides:       podman-podmansh = %{epoch}:%{version}-%{release}

%description -n podmansh
podmansh is a link to the podman binary that runs a confined login and user shell inside a
container.

%prep

%build

%install
cp -a %{gl_payload}/main/. %{buildroot}/
cp -a %{gl_payload}/docker/. %{buildroot}/
cp -a %{gl_payload}/sh/. %{buildroot}/
# A directory that two packages own has to have the same mode in both, or the transaction
# stops on a conflict: Fedora's catatonit owns /usr/libexec/podman as 0755, and the payload
# was written by whoever ran the build, with whatever umask. Nothing here is group or world
# writable.
chmod -R u+rwX,go+rX,go-w %{buildroot}
# The file lists are read from the payload, so a file it gains is owned by the package, and
# one the package names that is not there stops the build. Files under /etc are
# configuration, and the directories of the containers configuration are owned: nothing
# else would remove them.
lists=%{_topdir}/lists
mkdir -p "$lists"
filelist() { # <tree>
    ( cd "$1" && find . -mindepth 1 \( -type f -o -type l \) -print | sed 's|^\.||' | LC_ALL=C sort ) \
        | sed -e 's|^\(/etc/.*\)$|%%config(noreplace) \1|'
}
filelist %{gl_payload}/main > "$lists/podman.files"
( cd %{gl_payload}/main && find etc/containers usr/share/containers usr/libexec/podman -type d -print \
    | sed 's|^|/|' | LC_ALL=C sort ) | sed 's|^|%%dir |' >> "$lists/podman.files"
filelist %{gl_payload}/docker > "$lists/podman-docker.files"
filelist %{gl_payload}/sh > "$lists/podmansh.files"

%files -f %{_topdir}/lists/podman.files

%files docker -f %{_topdir}/lists/podman-docker.files

%files -n podmansh -f %{_topdir}/lists/podmansh.files
