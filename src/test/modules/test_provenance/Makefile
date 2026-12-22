# src/test/modules/test_provenance/Makefile

MODULE_big = test_provenance
OBJS = \
	$(WIN32RES) \
	test_provenance.o
PGFILEDESC = "test_provenance - report the provenance of function calls"

EXTENSION = test_provenance_script
DATA = test_provenance_script--1.0.sql

REGRESS = test_provenance xml
ISOLATION = recheck
EXTRA_INSTALL = src/test/modules/plsample contrib/file_fdw

ifdef USE_PGXS
PG_CONFIG = pg_config
PGXS := $(shell $(PG_CONFIG) --pgxs)
include $(PGXS)
else
subdir = src/test/modules/test_provenance
top_builddir = ../../../..
include $(top_builddir)/src/Makefile.global
include $(top_srcdir)/contrib/contrib-global.mk
endif
