# Makefile for psd
#
# SPDX-License-Identifier: GPL-2.0-or-later

# Evaluate parameters
PSD_LBIN ?= /usr/local/bin
PSD_BIN  ?= /usr/bin
PSD_ULIB ?= /usr/lib/udev
PSD_SYSD ?= /usr/lib/systemd/system
PSD_RUN  ?= /run/psd
PSD_VAR  ?= /var/lib/psd
PSD_SYSC ?= /etc/systemd/system
PSD_DBUS ?= /usr/share/dbus-1/system-services
PSD_DBUS_CONF ?= /etc/dbus-1/system.d

# Catenate DESTDIR to paths
_LBIN = $(DESTDIR)$(PSD_LBIN)
_BIN  = $(DESTDIR)$(PSD_BIN)
_ULIB = $(DESTDIR)$(PSD_ULIB)
_SYSD = $(DESTDIR)$(PSD_SYSD)
_SYSC = $(DESTDIR)$(PSD_SYSC)
_DBUS = $(DESTDIR)$(PSD_DBUS)
_DBUS_CONF = $(DESTDIR)$(PSD_DBUS_CONF)
_RUN  = $(DESTDIR)$(PSD_RUN)
_VAR  = $(DESTDIR)$(PSD_VAR)

SED = sed \
	-e "s|@PSDVER@|$(PSDVER)|g" \
	-e "s|@PSD_BIN@|$(PSD_BIN)|g" \
	-e "s|@PSD_RUN@|$(PSD_RUN)|g" \
	-e "s|@PSD_VAR@|$(PSD_VAR)|g" \
	-e "s|@PSD_LBIN@|$(PSD_LBIN)|g" \
	-e "s|@PSD_ULIB@|$(PSD_ULIB)|g" \
	-e "s|@PSD_SYSD@|$(PSD_SYSD)|g" \
	-e "s|@PSD_SYSC@|$(PSD_SYSC)|g" \
	-e "s|@PSD_DBUS@|$(PSD_DBUS)|g" \
	-e "s|@PSD_DBUS_CONF@|$(PSD_DBUS_CONF)|g"

INFILES = \
	Dbus/psd-dbus.py \
	Dbus/psd-dbus.service \
	Dbus/net.hadess.PowerProfiles.service \
	Dbus/org.freedesktop.UPower.PowerProfiles.conf \
	Dbus/org.freedesktop.UPower.PowerProfiles.service \
	psd \
	psd.rules \
	psd.service

# Make targets
all: $(INFILES)

$(INFILES): %: %.in
	$(SED) $< > $@

clean:
	rm -f $(INFILES)
	rm -f *.log

install-psd: all
	# Package psd daemon
	install -D -m 755 Dbus/psd-dbus.py $(_LBIN)/psd-dbus.py
	install -D -m 644 Dbus/psd-dbus.service $(_SYSC)/psd-dbus.service
	install -D -m 644 Dbus/net.hadess.PowerProfiles.service $(_DBUS)/net.hadess.PowerProfiles.service
	install -D -m 644 Dbus/org.freedesktop.UPower.PowerProfiles.conf $(_DBUS_CONF)/org.freedesktop.UPower.PowerProfiles.conf
	install -D -m 644 Dbus/org.freedesktop.UPower.PowerProfiles.service $(_DBUS)/org.freedesktop.UPower.PowerProfiles.service
	install -D -m 755 psd $(_BIN)/psd
	install -D -m 644 psd.rules $(_ULIB)/rules.d/85-psd.rules
	install -D -m 644 psd.service $(_SYSD)/psd.service
	install -d -m 755 $(_VAR)

install-scx:
	# Package scx_p2dq scheduler (pre-compiled)
	install -D -m 755 scx/target/release/scx_p2dq $(_LBIN)/scx_p2dq

install: install-psd install-scx

uninstall-psd:
	# Package psd daemon
	rm -f $(_BIN)/psd
	rm -f $(_ULIB)/rules.d/85-psd.rules
	rm -f $(_SYSD)/psd.service
	rm -f $(_LBIN)/psd-dbus.py
	rm -f $(_SYSC)/psd-dbus.service
	rm -f $(_DBUS)/net.hadess.PowerProfiles.service
	rm -f $(_DBUS_CONF)/org.freedesktop.UPower.PowerProfiles.conf
	rm -f $(_DBUS)/org.freedesktop.UPower.PowerProfiles.service
	# Note: $(_VAR) directory is intentionally NOT deleted to preserve daemon state (psd-state.conf)
	# This allows the learned parameters to survive uninstall/reinstall cycles

uninstall-scx:
	# Package scx_p2dq scheduler
	rm -f $(_LBIN)/scx_p2dq

uninstall: uninstall-psd uninstall-scx
