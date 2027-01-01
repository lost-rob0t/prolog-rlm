# Installing prolog-rlm

`prolog-rlm` ships as one SWI-Prolog pack. Every installation channel installs
the same `prolog/`, `app/`, `skills/`, and `pack.pl` contents plus the
`prolog-rlm` and `prolog-rlm-zara` commands where the platform supports
commands.

The pack provides:

```prolog
:- use_module(library(rlm)).
```

and the SWI-Prolog pack app:

```sh
swipl -q prolog-rlm demo
```

## Nix flake

```sh
nix run github:lost-rob0t/prolog-rlm -- demo
nix profile install github:lost-rob0t/prolog-rlm
```

The flake exports `packages.<system>.prolog-rlm` (default),
`apps.<system>.prolog-rlm` (default), and `bin/prolog-rlm` and
`bin/prolog-rlm-zara`. The package attaches its pack through
`SWIPL_PACK_PATH` in the setup hook. See `docs/nix-packaging.md`.

## SWI-Prolog pack

Install into the user pack directory:

```sh
swipl pack install https://github.com/lost-rob0t/prolog-rlm
```

or from a checkout:

```sh
swipl pack install .
```

After installation, from any directory:

```sh
swipl -q -g "use_module(library(rlm)),rlm:rlm_ready,halt"
```

On SWI-Prolog 9.1.18 or newer the pack also provides the app entrypoints:

```sh
swipl -q prolog-rlm demo
```

A pack installed with `swipl pack install` does not add shell commands to
`PATH`; use the pack app on 9.1.18+, `make install`, or a distro package for
the `prolog-rlm` command on older SWI-Prolog 9.0.x releases.

## make install

```sh
make install PREFIX=/usr/local
```

Variables:

- `PREFIX` (default `/usr/local`) controls `BINDIR` and the default `PACKDIR`.
- `BINDIR` defaults to `$(PREFIX)/bin`.
- `PACKDIR` defaults to `$(PREFIX)/share/swi-prolog/pack`, producing
  `$(PACKDIR)/prolog_rlm`.
- `DESTDIR` stages the whole install without changing embedded paths.

The generated `prolog-rlm` and `prolog-rlm-zara` launchers locate the pack
relative to the install prefix (falling back to the configured `PACKDIR`), so
they run from outside the checkout. Use `PROLOG_RLM_PACK_DIR` to relocate a
staged install and `PROLOG_RLM_SWIPL` to choose a different `swipl` executable.

For plain `swipl` to attach the pack in other programs, either export:

```sh
export SWIPL_PACK_PATH="$(PREFIX)/share/swi-prolog/pack${SWIPL_PACK_PATH:+:$SWIPL_PACK_PATH}"
```

or install the pack into SWI-Prolog's own `extra-pack` directory, for example:

```sh
make install PREFIX=/usr PACKDIR=/usr/lib/swi-prolog/extra-pack
```

`make install` only copies the pack and launchers; it does not compile the
optional Tree-sitter foreign module. `test/install_smoke.sh` stages an install,
runs both commands from outside the checkout, and loads `library(rlm)` through
the installed pack.

## Debian / Ubuntu (apt)

Metadata lives in `debian/`. Build a binary package from the checkout:

```sh
dpkg-buildpackage -us -uc -b
sudo apt install ../prolog-rlm_0.1.0_all.deb
```

The package installs the pack at `/usr/lib/swi-prolog/extra-pack/prolog_rlm`
and the commands at `/usr/bin/prolog-rlm` and `/usr/bin/prolog-rlm-zara`. It
depends on `swi-prolog-nox` (or `swi-prolog`). `PACKDIR` can be overridden in
`debian/rules` for a different SWI-Prolog layout.

## Arch Linux (pacman)

`packaging/PKGBUILD` builds from the tagged source tarball. For a local
checkout:

```sh
make dist
mkdir -p build/arch
cp packaging/PKGBUILD dist/prolog-rlm-0.1.0.tar.gz build/arch/
(cd build/arch && makepkg -f)
sudo pacman -U build/arch/prolog-rlm-0.1.0-1-any.pkg.tar.zst
```

The package installs the pack at `/usr/lib/swi-prolog/extra-pack/prolog_rlm`
and the commands under `/usr/bin`.

## Fedora / RHEL (dnf)

`packaging/prolog-rlm.spec` builds a noarch RPM from the source tarball:

```sh
make dist
mkdir -p build/rpm/{BUILD,RPMS,SOURCES,SPECS,SRPMS}
cp dist/prolog-rlm-0.1.0.tar.gz build/rpm/SOURCES/
rpmbuild --define "_topdir $PWD/build/rpm" -ba packaging/prolog-rlm.spec
sudo dnf install build/rpm/RPMS/noarch/prolog-rlm-0.1.0-1.*.noarch.rpm
```

The spec installs the pack under `%{_libdir}/swi-prolog/extra-pack/prolog_rlm`
and the commands under `%{_bindir}`.

## Source tarball

`make dist` writes `dist/prolog-rlm-<version>.tar.gz` from `HEAD` using
`git archive`; the tarball prefixes the tree with `prolog-rlm-<version>/` and is
the input expected by the Arch and RPM recipes.
