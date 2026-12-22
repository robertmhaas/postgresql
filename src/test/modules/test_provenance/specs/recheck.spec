# When a row to be updated turns out to have been updated by another
# transaction in the meantime, the new version of the row is checked against
# the query's conditions again, and the new values are computed again.  The
# functions called for that should get the same provenance chains as the
# first time: here, the operator in wonderful's view because of the view, and
# the function in the UPDATE because the session named it.

setup
{
  CREATE ROLE regress_evil;
  CREATE ROLE regress_wonderful;
  CREATE FUNCTION evil_f(int4) RETURNS int4
    AS 'test_provenance', 'prov_int4' LANGUAGE C STRICT;
  CREATE FUNCTION evil_eq(int4, int4) RETURNS bool
    AS 'test_provenance', 'prov_int4_eq' LANGUAGE C STRICT;
  ALTER FUNCTION evil_f(int4) OWNER TO regress_evil;
  ALTER FUNCTION evil_eq(int4, int4) OWNER TO regress_evil;
  CREATE OPERATOR === (leftarg = int4, rightarg = int4, function = evil_eq);
  ALTER OPERATOR === (int4, int4) OWNER TO regress_evil;
  CREATE TABLE rechecked (k int4, v int4);
  INSERT INTO rechecked VALUES (1, 10);
  GRANT SELECT, UPDATE ON rechecked TO regress_wonderful;
  CREATE VIEW wonderful_rechecked AS SELECT * FROM rechecked WHERE k === 1;
  ALTER VIEW wonderful_rechecked OWNER TO regress_wonderful;
}

teardown
{
  DROP VIEW wonderful_rechecked;
  DROP TABLE rechecked;
  DROP OPERATOR === (int4, int4);
  DROP FUNCTION evil_f(int4);
  DROP FUNCTION evil_eq(int4, int4);
  DROP ROLE regress_evil;
  DROP ROLE regress_wonderful;
}

session s1
step s1_begin	{ BEGIN; }
step s1_update	{ UPDATE rechecked SET v = v + 1; }
step s1_commit	{ COMMIT; }

session s2
step s2_update	{ UPDATE wonderful_rechecked SET v = evil_f(v); }
step s2_select	{ SELECT k, v FROM rechecked; }

permutation s1_begin s1_update s2_update s1_commit s2_select
