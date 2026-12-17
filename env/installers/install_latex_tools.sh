#!/bin/bash

set -euo pipefail

# shellcheck source-path=SCRIPTDIR
# shellcheck source=./_lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/_lib.sh"

#--- Texbuild ---#

cp "$HOME/texBuild.py" /bin/texBuild.py \
 && python "$HOME/install_texbuild.py" \
 && rm "$HOME/install_texbuild.py" "$HOME"/texBuild*

#--- Texcount ---#
mkdir texcount_tmp \
 && cd texcount_tmp \
 && wget --tries=5 --waitretry=5 --retry-connrefused \
    https://app.uio.no/ifi/texcount/download.php?file=texcount_3_2_0_41.zip \
 && unzip download.php?file=texcount_3_2_0_41.zip \
 && mv texcount.pl /usr/bin/texcount \
 && chmod +x /usr/bin/texcount \
 && cd .. \
 && rm -rf texcount_tmp

#--- LaTeX packages ---#
# latexmk drives jupyter-book's `--pdf` export (myst -> TeX -> latexmk); without
# it `jupyter-book build --pdf` fails with "latexmk: not found". The TeX engines
# themselves (xelatex/pdflatex) are already present.
#
# latexmk is NOT installable here: it is absent from this base image's apt repos
# ("Unable to locate package latexmk") and the system tlmgr is Debian-disabled.
# It is a self-contained Perl script, so fetch it straight from CTAN onto PATH.
# fonts-lmodern still comes from apt.
apt_install fonts-lmodern

# mirror.ctan.org redirects to a random mirror per request; a dead one
# fails the whole build (wget exit 4). Retries re-hit the redirector, so
# each attempt likely lands on a different mirror. No -q: keep the error
# in the build log.
wget --tries=5 --waitretry=5 --retry-connrefused -nv \
  -O /usr/local/bin/latexmk \
  https://mirror.ctan.org/support/latexmk/latexmk.pl
chmod +x /usr/local/bin/latexmk
latexmk --version
