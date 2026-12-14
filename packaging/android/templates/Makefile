# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

.DEFAULT_GOAL := apk
-include local.mk
HOST ?= @HOST@
HOSTS ?= $(HOST)
RUNTIME ?= /usr/libexec/egcl/android
SDK ?= $(if $(ANDROID_HOME),$(ANDROID_HOME),$(if $(ANDROID_SDK_ROOT),$(ANDROID_SDK_ROOT),$(HOME)/Android/Sdk))
SDK_BUILD_TOOLS ?= 35.0.0
BUILD_TOOLS ?=
ANDROID_JAR ?=
SERIAL ?=
export KEYSTORE KEY_ALIAS KEYSTORE_PASSWORD KEY_PASSWORD

.PHONY: apk release verify doctor install-tools install run logcat clean help
apk release verify doctor install-tools install run logcat:
	python3 build-apk.py $@ --hosts "$(HOSTS)" --runtime "$(RUNTIME)" \
	  --sdk "$(SDK)" --build-tools "$(BUILD_TOOLS)" --android-jar "$(ANDROID_JAR)" --serial "$(SERIAL)" --sdk-build-tools "$(SDK_BUILD_TOOLS)"

clean:
	rm -rf build

help:
	@echo 'make [HOST=aarch64-linux-android|x86_64-linux-android]'
	@echo 'make HOSTS="aarch64-linux-android x86_64-linux-android"'
	@echo 'Targets: apk release verify doctor install-tools install run logcat clean'
	@echo 'Select a phone/emulator with SERIAL=...; set SDK in local.mk.'
