# Copyright (c) 2026, PostgreSQL Global Development Group

test_provenance_sources = files(
  'test_provenance.c',
)

if host_system == 'windows'
  test_provenance_sources += rc_lib_gen.process(win32ver_rc, extra_args: [
    '--NAME', 'test_provenance',
    '--FILEDESC', 'test_provenance - report the provenance of function calls',])
endif

test_provenance = shared_module('test_provenance',
  test_provenance_sources,
  kwargs: pg_test_mod_args,
)
test_install_libs += test_provenance

test_install_data += files(
  'test_provenance_script--1.0.sql',
  'test_provenance_script.control',
)

tests += {
  'name': 'test_provenance',
  'sd': meson.current_source_dir(),
  'bd': meson.current_build_dir(),
  'regress': {
    'sql': [
      'test_provenance',
      'xml',
    ],
  },
  'isolation': {
    'specs': [
      'recheck',
    ],
  },
}
