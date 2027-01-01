/* Install channels and SWI pack app packaging.
   Verified 2027-01-01 by task install-packaging. */

install_channel(make_install,
    'make install PREFIX=... DESTDIR=... PACKDIR=... installs the pack at $(PACKDIR)/prolog_rlm plus prolog-rlm/prolog-rlm-zara launchers; bin/prolog-rlm.pl stays inside the pack').
install_channel(swi_pack,
    'swipl pack install . provides library(rlm) and pack apps from app/*.pl; swipl -q prolog-rlm demo works from any cwd without a PATH wrapper').
install_channel(nix_flake,
    'flake package default; apps.prolog-rlm is default; package installs bin/prolog-rlm, bin/prolog-rlm-zara, bin/prolog-rlm-swipl; checks packaged-library-load, wrapper-load, cli-wrapper, zara-wrapper-help').
install_channel(debian,
    'debian/ builds via dpkg-buildpackage without debhelper; pack at /usr/lib/swi-prolog/extra-pack; dpkg-gencontrol -Pdebian/prolog-rlm').
install_channel(arch,
    'packaging/PKGBUILD consumes make dist tarball; pack at /usr/lib/swi-prolog/extra-pack').
install_channel(rpm,
    'packaging/prolog-rlm.spec consumes make dist tarball; pack at %{_libdir}/swi-prolog/extra-pack').

swi_pack_app_rule(
    'app/<name>.pl is added to file_search_path(app, ...) when the pack attaches; swipl <name> [args] runs initialization(main, main) on SWI 9.1.18+; verified on 9.2.9 and 10.0.2; Ubuntu 9.0.4 lacks swipl <app> dispatch and treats the name as a source file').
pack_smoke_rule(
    'test/pack_install_smoke.pl fails if a same-named pack is already attached from the user pack dir; a stray ~/.local/share/swi-prolog/pack/prolog_rlm shadows temp-dir pack installs').
