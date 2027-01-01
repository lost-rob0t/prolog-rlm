Name:           prolog-rlm
Version:        0.1.0
Release:        1%{?dist}
Summary:        Prolog-native Recursive Language Model runtime
License:        Unspecified
URL:            https://github.com/lost-rob0t/prolog-rlm
Source0:        %{name}-%{version}.tar.gz
BuildArch:      noarch
BuildRequires:  swi-prolog
Requires:       swi-prolog

%description
A Prolog-native language-model harness and agent runtime built around
Recursive Language Models (RLMs), with a command-line facade and an
SWI-Prolog library interface.

%prep
%autosetup -n %{name}-%{version}

%install
make install DESTDIR=%{buildroot} PREFIX=/usr PACKDIR=%{_libdir}/swi-prolog/extra-pack

%files
%{_bindir}/prolog-rlm
%{_bindir}/prolog-rlm-zara
%{_libdir}/swi-prolog/extra-pack/prolog_rlm
%doc README.md
