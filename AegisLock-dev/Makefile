# ================================================================
#  AegisLock — Makefile (Python)
# ================================================================
#  Prérequis :
#    pip install -r requirements.txt
#    (ou : pip install PyGObject bleak)
#    Sur Debian/Ubuntu : sudo apt install libgirepository1.0-dev
#                         gir1.2-gtk-3.0 python3-gi
#
#  Commandes :
#    make          — lancer l'application
#    make run      — alias de make
#    make install  — installer les dépendances pip
#    make lint     — vérifier la syntaxe
#    make test     — lancer les tests unitaires (tests/)
#    make clean    — supprimer les caches Python
# ================================================================

PYTHON ?= python3

.PHONY: all run install lint test clean

all: run

run:
	$(PYTHON) -m src.main

install:
	$(PYTHON) -m pip install -r requirements.txt

lint:
	$(PYTHON) -m compileall -q \
	  src/main.py \
	  src/app.py \
	  src/css.py \
	  src/assets.py \
	  src/persistence.py \
	  src/ble/ble.py \
	  src/ble/qrcode.py \
	  src/gatt/gatt.py \
	  src/gatt/ecies_server.py \
	  src/platform/__init__.py \
	  src/platform/linux.py \
	  src/platform/windows/__init__.py \
	  src/platform/windows/lock.py \
	  src/platform/windows/unlock.py \
	  src/platform/windows/session.py \
	  src/platform/windows/service/__init__.py \
	  src/platform/windows/service/protocol.py \
	  src/platform/windows/service/tlv.py \
	  src/platform/windows/service/pipe_server.py \
	  src/platform/windows/service/winservice.py \
	  src/platform/windows/service/__main__.py \
	  src/ui/setup.py \
	  src/ui/settings.py \
	  src/ui/sidebar.py
	@echo "✓ Aucune erreur de syntaxe"

test:
	$(PYTHON) -m unittest discover -s tests -v

clean:
	find . -type d -name __pycache__ -exec rm -rf {} + 2>/dev/null || true
	find . -name '*.pyc' -delete 2>/dev/null || true

