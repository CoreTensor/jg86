# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
# jg86 — i686-compatible CPU (microcoded, x87 FPU, MMU).  See README.md.
# Project rules: jg86.mk; shared rules: rtl-build/mk.
# Dependencies default to the pinned submodules; override any of them
# with a live checkout, e.g. make check RTL_BUILD=../rtl-build
RTL_BUILD ?= rtl-build
COMMON    ?= common
CT_DEPS   := RTL_BUILD COMMON
ifeq ($(wildcard $(RTL_BUILD)/mk/core.mk),)
.DEFAULT_GOAL := help
setup: ; git submodule update --init
.DEFAULT: ; @echo "rtl-build not found at '$(RTL_BUILD)': run 'make setup' or pass RTL_BUILD=<dir>"; exit 1
else
include $(RTL_BUILD)/mk/core.mk
include jg86.mk
endif
