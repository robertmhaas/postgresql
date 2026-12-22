--
-- Tests of the provenance with which functions are called.
--
-- Each function created from test_provenance.c raises a NOTICE showing the
-- provenance chain in its FmgrInfo, once per FmgrInfo. The chain says why
-- the function is being called and does not include the function itself.
--
-- alice writes every statement under test. wonderful, fantastic and evil
-- own the objects that those statements reach.
--

CREATE ROLE regress_alice;
CREATE ROLE regress_wonderful;
CREATE ROLE regress_fantastic;
CREATE ROLE regress_evil;

CREATE SCHEMA prov;
GRANT ALL ON SCHEMA prov TO PUBLIC;
SET search_path = prov;

-- evil's functions
CREATE FUNCTION evil_f(int4) RETURNS int4
	AS 'test_provenance', 'prov_int4' LANGUAGE C STRICT;
CREATE FUNCTION evil_immutable(int4) RETURNS int4
	AS 'test_provenance', 'prov_int4' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_eq(int4, int4) RETURNS bool
	AS 'test_provenance', 'prov_int4_eq' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_ne(int4, int4) RETURNS bool
	AS 'test_provenance', 'prov_int4_ne' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_lt(int4, int4) RETURNS bool
	AS 'test_provenance', 'prov_int4_lt' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_gt(int4, int4) RETURNS bool
	AS 'test_provenance', 'prov_int4_gt' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_trigger() RETURNS trigger
	AS 'test_provenance', 'prov_trigger' LANGUAGE C;
CREATE FUNCTION evil_pl(int4, int4) RETURNS int4
	AS 'test_provenance', 'prov_int4_pl' LANGUAGE C STRICT;
CREATE FUNCTION evil_srf(int4) RETURNS SETOF int4
	AS 'test_provenance', 'prov_int4_srf' LANGUAGE C STRICT;
CREATE PROCEDURE evil_procedure(int4)
	AS 'test_provenance', 'prov_int4' LANGUAGE C;
ALTER FUNCTION evil_pl(int4, int4) OWNER TO regress_evil;
ALTER FUNCTION evil_srf(int4) OWNER TO regress_evil;
ALTER PROCEDURE evil_procedure(int4) OWNER TO regress_evil;
ALTER FUNCTION evil_f(int4) OWNER TO regress_evil;
ALTER FUNCTION evil_immutable(int4) OWNER TO regress_evil;
ALTER FUNCTION evil_eq(int4, int4) OWNER TO regress_evil;
ALTER FUNCTION evil_ne(int4, int4) OWNER TO regress_evil;
ALTER FUNCTION evil_lt(int4, int4) OWNER TO regress_evil;
ALTER FUNCTION evil_gt(int4, int4) OWNER TO regress_evil;
ALTER FUNCTION evil_trigger() OWNER TO regress_evil;

-- wonderful's function, for an operator of wonderful's
CREATE FUNCTION wonderful_eq(int4, int4) RETURNS bool
	AS 'test_provenance', 'prov_int4_eq' LANGUAGE C STRICT IMMUTABLE;
ALTER FUNCTION wonderful_eq(int4, int4) OWNER TO regress_wonderful;

-- a table that alice owns, with one row
SET SESSION AUTHORIZATION regress_alice;
CREATE TABLE t (a int4, b int4);
INSERT INTO t VALUES (1, 2);
GRANT SELECT ON t TO PUBLIC;
RESET SESSION AUTHORIZATION;

--
-- A function call that alice wrote
--
SET SESSION AUTHORIZATION regress_alice;
SELECT evil_f(a) FROM t;
RESET SESSION AUTHORIZATION;

--
-- Other calls that alice wrote: a function in FROM, a set-returning function
-- in FROM and in the select list, and a procedure
--
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM evil_f(1);
SELECT * FROM evil_srf(1);
SELECT evil_srf(a) FROM t;
CALL evil_procedure(1);
RESET SESSION AUTHORIZATION;

--
-- wonderful's aggregate, whose transition and final functions are evil's,
-- used as an aggregate and as a window function
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE AGGREGATE wonderful_sum(int4) (sfunc = evil_pl, stype = int4,
									  finalfunc = evil_f, initcond = '0');
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_sum(a) FROM t;
SELECT wonderful_sum(a) OVER () FROM t;
RESET SESSION AUTHORIZATION;

--
-- A function call in wonderful's view
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_view AS SELECT evil_f(a) AS a FROM t;
GRANT SELECT ON wonderful_view TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_view;
RESET SESSION AUTHORIZATION;

--
-- wonderful's view over fantastic's view
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE VIEW fantastic_view AS SELECT evil_f(a) AS a FROM t;
GRANT SELECT ON fantastic_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_outer_view AS SELECT a FROM fantastic_view;
GRANT SELECT ON wonderful_outer_view TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_outer_view;
RESET SESSION AUTHORIZATION;

--
-- evil's operator, used by alice
--
SET SESSION AUTHORIZATION regress_evil;
CREATE OPERATOR === (leftarg = int4, rightarg = int4, function = evil_eq);
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT a === b FROM t;
RESET SESSION AUTHORIZATION;

--
-- wonderful's view compares with a list of VALUES using evil's operator.  The
-- planner turns the list into an array, and the comparison still came from
-- the view.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_values_view AS
	SELECT a FROM t WHERE a === ANY (VALUES (1), (2));
GRANT SELECT ON wonderful_values_view TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_values_view;
RESET SESSION AUTHORIZATION;

--
-- wonderful's operator, whose negator is evil's
--
SET SESSION AUTHORIZATION regress_evil;
CREATE OPERATOR !=== (leftarg = int4, rightarg = int4, function = evil_ne);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE OPERATOR ==== (leftarg = int4, rightarg = int4,
					  function = wonderful_eq);
RESET SESSION AUTHORIZATION;
-- only a superuser can link operators with different owners
ALTER OPERATOR ==== (int4, int4) SET (negator = !===);

SET SESSION AUTHORIZATION regress_alice;
SELECT a FROM t WHERE NOT (a ==== b);
RESET SESSION AUTHORIZATION;

--
-- evil's operator, evaluated at plan time
--
SET SESSION AUTHORIZATION regress_alice;
SELECT 1 === 2;
RESET SESSION AUTHORIZATION;

--
-- SQL functions of wonderful's that are inlined: one stored as text, one as
-- a parse tree, and one in FROM
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_sql(int4) RETURNS int4
	LANGUAGE sql AS 'SELECT evil_f($1)';
CREATE FUNCTION wonderful_sql_body(int4) RETURNS int4
	LANGUAGE sql RETURN evil_f($1);
CREATE FUNCTION wonderful_sql_srf(int4) RETURNS SETOF int4
	LANGUAGE sql STABLE AS 'SELECT evil_f($1)';
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_sql(a) FROM t;
SELECT wonderful_sql_body(a) FROM t;
SELECT * FROM wonderful_sql_srf(1);
RESET SESSION AUTHORIZATION;

--
-- SQL functions of wonderful's that are executed, not inlined.  The second
-- is executed while planning alice's query, and evil's function is in turn
-- called while planning the body of wonderful's.
--
-- The plan for a function's body is kept and used by every caller, each of
-- which gets a chain of its own: fantastic's view calls the first function
-- too, between two calls that alice makes herself.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_sql_limit(int4) RETURNS int4
	LANGUAGE sql AS 'SELECT evil_f($1) LIMIT 1';
CREATE FUNCTION wonderful_sql_immutable(int4) RETURNS int4
	LANGUAGE sql IMMUTABLE AS 'SELECT evil_immutable($1)';
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_fantastic;
CREATE VIEW fantastic_sql_view AS SELECT wonderful_sql_limit(a) FROM t;
GRANT SELECT ON fantastic_sql_view TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_sql_limit(a) FROM t;
SELECT wonderful_sql_immutable(1);
SELECT * FROM fantastic_sql_view;
SELECT wonderful_sql_limit(a) FROM t;
RESET SESSION AUTHORIZATION;

--
-- fantastic's operator, implemented by a SQL function of wonderful's that
-- is inlined
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_sql_eq(int4, int4) RETURNS bool
	LANGUAGE sql AS 'SELECT evil_f($1) = $2';
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE OPERATOR ===== (leftarg = int4, rightarg = int4,
					   function = wonderful_sql_eq);
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT a ===== b FROM t;
RESET SESSION AUTHORIZATION;

--
-- A built-in function that runs a query it is given
--
SET SESSION AUTHORIZATION regress_alice;
SELECT ts_rewrite('a'::tsquery,
	'SELECT ''a''::tsquery, ''b''::tsquery WHERE prov.evil_f(1) = 1');
RESET SESSION AUTHORIZATION;

--
-- PL/pgSQL functions of wonderful's.  The first evaluates a simple
-- expression, whose compiled form is kept for the whole transaction and
-- used by every caller: fantastic's view calls the function between two
-- calls that alice makes herself.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_plpgsql(int4) RETURNS int4
	LANGUAGE plpgsql AS 'BEGIN RETURN evil_f($1); END';
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_fantastic;
CREATE VIEW fantastic_plpgsql_view AS SELECT wonderful_plpgsql(a) FROM t;
GRANT SELECT ON fantastic_plpgsql_view TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
BEGIN;
SELECT wonderful_plpgsql(a) FROM t;
SELECT * FROM fantastic_plpgsql_view;
SELECT wonderful_plpgsql(a) FROM t;
COMMIT;
RESET SESSION AUTHORIZATION;

--
-- A query that is not a simple expression, a FOR loop over a query, a
-- dynamic query, and a function that calls itself so that the simple
-- expression is already in use.  Each plan is kept; the second call of each
-- function comes through fantastic's view.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_plpgsql_query(int4) RETURNS int4
	LANGUAGE plpgsql AS $$
DECLARE
	result int4;
BEGIN
	SELECT evil_f(a) INTO result FROM t WHERE a = $1;
	RETURN result;
END$$;
CREATE FUNCTION wonderful_plpgsql_loop(int4) RETURNS int4
	LANGUAGE plpgsql AS $$
DECLARE
	r record;
BEGIN
	FOR r IN SELECT evil_f(a) AS x FROM t WHERE a = $1 LOOP
		RETURN r.x;
	END LOOP;
	RETURN NULL;
END$$;
CREATE FUNCTION wonderful_plpgsql_dynamic(int4) RETURNS int4
	LANGUAGE plpgsql AS $$
DECLARE
	result int4;
BEGIN
	EXECUTE 'SELECT evil_f($1)' INTO result USING $1;
	RETURN result;
END$$;
CREATE FUNCTION wonderful_plpgsql_recursive(int4) RETURNS int4
	LANGUAGE plpgsql AS $$
BEGIN
	RETURN CASE WHEN $1 > 1 THEN wonderful_plpgsql_recursive($1 - 1)
		ELSE 0 END + evil_f($1);
END$$;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_fantastic;
CREATE VIEW fantastic_plpgsql_query_view AS
	SELECT wonderful_plpgsql_query(a), wonderful_plpgsql_loop(a),
		wonderful_plpgsql_dynamic(a) FROM t;
GRANT SELECT ON fantastic_plpgsql_query_view TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_plpgsql_query(a), wonderful_plpgsql_loop(a),
	wonderful_plpgsql_dynamic(a) FROM t;
SELECT * FROM fantastic_plpgsql_query_view;
SELECT wonderful_plpgsql_recursive(2);
RESET SESSION AUTHORIZATION;

--
-- fantastic's tables, with a column default, a CHECK constraint and an
-- expression index
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_default (a int4, b int4 DEFAULT evil_f(7));
CREATE TABLE fantastic_check (a int4 CHECK (evil_f(a) > 0));
CREATE TABLE fantastic_index (a int4);
CREATE INDEX ON fantastic_index (evil_immutable(a));
GRANT ALL ON fantastic_default, fantastic_check, fantastic_index TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_default (a) VALUES (1);
INSERT INTO fantastic_check VALUES (1);
INSERT INTO fantastic_index VALUES (1);
RESET SESSION AUTHORIZATION;

--
-- fantastic's table with a stored generated column.  (A virtual one cannot
-- use a user-defined function.)
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_generated (a int4,
	b int4 GENERATED ALWAYS AS (evil_immutable(a)) STORED);
GRANT ALL ON fantastic_generated TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_generated VALUES (1);
RESET SESSION AUTHORIZATION;

--
-- fantastic's triggers: one fired before the row is inserted, one with a
-- WHEN clause that is fired after the statement, one that is deferred to the
-- end of the transaction, and one that is fired by TRUNCATE
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_before (a int4);
CREATE TRIGGER fantastic_before BEFORE INSERT ON fantastic_before
	FOR EACH ROW EXECUTE FUNCTION evil_trigger();
CREATE TABLE fantastic_after (a int4);
CREATE TRIGGER fantastic_after AFTER INSERT ON fantastic_after
	FOR EACH ROW WHEN (evil_f(NEW.a) > 0) EXECUTE FUNCTION evil_trigger();
CREATE TABLE fantastic_deferred (a int4);
CREATE CONSTRAINT TRIGGER fantastic_deferred AFTER INSERT ON fantastic_deferred
	DEFERRABLE INITIALLY DEFERRED
	FOR EACH ROW EXECUTE FUNCTION evil_trigger();
CREATE TABLE fantastic_truncate (a int4);
CREATE TRIGGER fantastic_truncate BEFORE TRUNCATE ON fantastic_truncate
	FOR EACH STATEMENT EXECUTE FUNCTION evil_trigger();
GRANT ALL ON fantastic_before, fantastic_after, fantastic_deferred,
	fantastic_truncate TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_before VALUES (1);
INSERT INTO fantastic_after VALUES (1);
INSERT INTO fantastic_deferred VALUES (1);
TRUNCATE fantastic_truncate;
RESET SESSION AUTHORIZATION;

--
-- Event triggers that call evil's function.  Only a superuser can create or
-- own one.  They fire when alice creates a table, changes it so that it has
-- to be rewritten, and drops it; and when wonderful's PL/pgSQL function
-- creates a table on her behalf.
--
CREATE FUNCTION evil_event_trigger() RETURNS event_trigger
	AS 'test_provenance', 'prov_event_trigger' LANGUAGE C;
ALTER FUNCTION evil_event_trigger() OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_plpgsql_ddl() RETURNS void
	AS $$BEGIN CREATE TABLE prov.wonderful_made (a int4); END$$
	LANGUAGE plpgsql;
RESET SESSION AUTHORIZATION;
CREATE EVENT TRIGGER regress_prov_start ON ddl_command_start
	WHEN TAG IN ('CREATE TABLE') EXECUTE FUNCTION evil_event_trigger();
CREATE EVENT TRIGGER regress_prov_rewrite ON table_rewrite
	EXECUTE FUNCTION evil_event_trigger();
CREATE EVENT TRIGGER regress_prov_drop ON sql_drop
	WHEN TAG IN ('DROP TABLE') EXECUTE FUNCTION evil_event_trigger();

SET SESSION AUTHORIZATION regress_alice;
CREATE TABLE alice_event (a int4);
ALTER TABLE alice_event ALTER COLUMN a TYPE int8;
DROP TABLE alice_event;
SELECT wonderful_plpgsql_ddl();
RESET SESSION AUTHORIZATION;

DROP EVENT TRIGGER regress_prov_start, regress_prov_rewrite, regress_prov_drop;

--
-- evil's domain.  The first statement checks the constraint by way of a
-- CoerceToDomain node.  In the second, record_in calls domain_in as a type
-- input function, so the chain ends at the type input root.
--
-- A function that checks the constraint of its own accord says that it was
-- the one to do so.  jsonb_populate_record keeps what it needs for as long
-- as alice's query runs.  wonderful's PL/pgSQL function returns a domain over
-- a composite type, and is called by alice and then through fantastic's
-- view.  JSON_VALUE checks the constraint because of the RETURNING clause.
-- A cast to the domain in fantastic's view checks the constraint on account
-- of the view.
--
SET SESSION AUTHORIZATION regress_evil;
CREATE DOMAIN evil_domain AS int4 CHECK (evil_f(VALUE) > 0);
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
CREATE TYPE alice_composite AS (d evil_domain);
CREATE TYPE alice_plain AS (d int4);
SELECT '5'::evil_domain;
SELECT '(5)'::alice_composite;
SELECT jsonb_populate_record(NULL::alice_composite, '{"d": 5}');
SELECT JSON_VALUE(jsonb '5', '$' RETURNING evil_domain);
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_evil;
CREATE DOMAIN evil_composite_domain AS alice_plain
	CHECK (evil_f((VALUE).d) > 0);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_plpgsql_domain(int4) RETURNS evil_composite_domain
	AS $$BEGIN RETURN ROW($1); END$$ LANGUAGE plpgsql;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE VIEW fantastic_domain_view AS
	SELECT wonderful_plpgsql_domain(a) FROM t;
CREATE VIEW fantastic_coerce_view AS SELECT a::evil_domain AS d FROM t;
GRANT SELECT ON fantastic_domain_view, fantastic_coerce_view TO regress_alice;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_plpgsql_domain(5);
SELECT * FROM fantastic_domain_view;
SELECT * FROM fantastic_coerce_view;
RESET SESSION AUTHORIZATION;

--
-- A PL/pgSQL variable of that domain type checks the constraint when the
-- whole value, one field, or a query's result is assigned to it, and
-- wonderful's function is why.  Each variable looks the constraint up for
-- itself.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_plpgsql_record(int4) RETURNS int4 AS $$
DECLARE
	whole evil_composite_domain;
	field evil_composite_domain;
	result evil_composite_domain;
BEGIN
	whole := ROW($1);
	field.d := $1 + 1;
	SELECT $1 + 2 INTO result;
	RETURN whole.d + field.d + result.d;
END$$ LANGUAGE plpgsql;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_plpgsql_record(5);
RESET SESSION AUTHORIZATION;

--
-- A DO block that one of wonderful's functions executes.  The block has
-- provenances of its own, which go on into the function's.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_plpgsql_do() RETURNS void LANGUAGE plpgsql
	AS $$BEGIN DO 'BEGIN PERFORM evil_f(1); END'; END$$;
CREATE FUNCTION wonderful_sql_do() RETURNS void LANGUAGE sql
	AS $$DO 'BEGIN PERFORM evil_f(1); END'$$;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_plpgsql_do();
SELECT wonderful_sql_do();
RESET SESSION AUTHORIZATION;

--
-- evil's base type, converted to and from text for want of a cast.  The
-- output function's chain names the type, and the input function is called
-- as a type input function.  For each direction, the first statement makes
-- the call while planning and the second while executing.
-- A value that comes straight from a table's column has its type because the
-- table declares it, so the second statement's chain names the table.
--
-- The last three statements call the output function to send a value to the
-- client: as a query result, for COPY, and for EXPLAIN's SERIALIZE option.
-- Those chains name the table too, since the result column is its column.
--
CREATE TYPE evil_int;
CREATE FUNCTION evil_int_in(cstring) RETURNS evil_int
	AS 'test_provenance', 'prov_int4_in' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_int_out(evil_int) RETURNS cstring
	AS 'test_provenance', 'prov_int4_out' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_int_recv(internal) RETURNS evil_int
	AS 'test_provenance', 'prov_int4_recv' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_int_send(evil_int) RETURNS bytea
	AS 'test_provenance', 'prov_int4_send' LANGUAGE C STRICT IMMUTABLE;
CREATE TYPE evil_int (input = evil_int_in, output = evil_int_out,
					  receive = evil_int_recv, send = evil_int_send,
					  like = int4);
ALTER TYPE evil_int OWNER TO regress_evil;

SET SESSION AUTHORIZATION regress_alice;
CREATE TABLE alice_values (v evil_int, t text);
CREATE TYPE alice_composite_int AS (v evil_int);
INSERT INTO alice_values VALUES ('5', '6');
SELECT '5'::evil_int::text;
SELECT v::text FROM alice_values;
SELECT '6'::text::evil_int IS NOT NULL;
SELECT t::evil_int IS NOT NULL FROM alice_values;
SELECT v FROM alice_values;
COPY alice_values (v) TO STDOUT;
EXPLAIN (ANALYZE, SERIALIZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
	SELECT v FROM alice_values;
RESET SESSION AUTHORIZATION;

--
-- A procedure's result, sent after the procedure has ended the transaction
-- that the statement began in.  This one needs the extended query protocol.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE PROCEDURE wonderful_rollback(INOUT v evil_int)
	LANGUAGE plpgsql AS 'BEGIN ROLLBACK; END';
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
CALL wonderful_rollback($1) \bind '5' \g
RESET SESSION AUTHORIZATION;

--
-- evil's type sent and received in binary, by COPY: on its own, in an array
-- and in a composite value.
--
\getenv abs_builddir PG_ABS_BUILDDIR
\set filename :abs_builddir '/results/evil_binary.data'
CREATE TABLE binary_values (v evil_int, a evil_int[], r alice_composite_int);
INSERT INTO binary_values VALUES ('5', '{6}', '(7)');
COPY binary_values TO :'filename' (FORMAT binary);
COPY binary_values FROM :'filename' (FORMAT binary);

-- PL/pgSQL converting a value to text, as RAISE does
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_raise(evil_int) RETURNS void
	AS $$ BEGIN RAISE NOTICE 'value %', $1; END $$ LANGUAGE plpgsql;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_raise(v) FROM alice_values;
RESET SESSION AUTHORIZATION;

--
-- A procedural language converts an argument to text with the type's output
-- function.  It keeps the function lookup data for longer than one call, so
-- the chain starts at a system provenance that the language has registered.
--
CREATE EXTENSION plsample;
CREATE FUNCTION wonderful_plsample(v evil_int) RETURNS text
	LANGUAGE plsample AS 'body';
ALTER FUNCTION wonderful_plsample(evil_int) OWNER TO regress_wonderful;

SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_plsample(v) FROM alice_values;
RESET SESSION AUTHORIZATION;

--
-- fantastic's row security policy on a table of alice's
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_rls (a int4);
INSERT INTO fantastic_rls VALUES (1);
ALTER TABLE fantastic_rls ENABLE ROW LEVEL SECURITY;
CREATE POLICY fantastic_policy ON fantastic_rls USING (evil_f(a) > 0);
GRANT SELECT ON fantastic_rls TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM fantastic_rls;
RESET SESSION AUTHORIZATION;

--
-- wonderful's views over fantastic's tables: one over the table with the row
-- security policy, and others that alice inserts into and updates, over the
-- tables with a trigger, a column default and a CHECK constraint.  Each of
-- those is there because of the view.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_rls_view AS SELECT a FROM fantastic_rls;
CREATE VIEW wonderful_updatable AS
	SELECT a FROM fantastic_before WHERE evil_f(a) > 0;
CREATE VIEW wonderful_default_view AS SELECT a, b FROM fantastic_default;
CREATE VIEW wonderful_check_view AS SELECT a FROM fantastic_check;
CREATE VIEW wonderful_deferred_view AS SELECT a FROM fantastic_deferred;
GRANT ALL ON wonderful_rls_view, wonderful_updatable, wonderful_default_view,
	wonderful_check_view, wonderful_deferred_view TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_rls_view;
INSERT INTO wonderful_updatable VALUES (2);
UPDATE wonderful_updatable SET a = 3;
INSERT INTO wonderful_default_view (a) VALUES (2);
INSERT INTO wonderful_check_view VALUES (2);
RESET SESSION AUTHORIZATION;

--
-- A deferred trigger fires with the chain it would have had if it had fired
-- at once, however long ago the statement that queued the event finished.
-- The first transaction queues three events for fantastic's deferred trigger:
-- the first and third by inserting into its table, the second through
-- wonderful's view.  The trigger's function is looked up again each time the
-- chain changes.  In the second transaction it is SET CONSTRAINTS that fires
-- the trigger, and in the third the event is queued in a subtransaction.
--
SET SESSION AUTHORIZATION regress_alice;
BEGIN;
INSERT INTO fantastic_deferred VALUES (2);
INSERT INTO wonderful_deferred_view VALUES (3);
INSERT INTO fantastic_deferred VALUES (4);
COMMIT;
BEGIN;
INSERT INTO wonderful_deferred_view VALUES (5);
SET CONSTRAINTS ALL IMMEDIATE;
COMMIT;
BEGIN;
SAVEPOINT s;
INSERT INTO wonderful_deferred_view VALUES (6);
RELEASE SAVEPOINT s;
COMMIT;
RESET SESSION AUTHORIZATION;

--
-- wonderful's PL/pgSQL function selects an integer into a variable of evil's
-- type.  PL/pgSQL converts the value of its own accord, and keeps the
-- compiled conversion for every function in the session to use.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_plpgsql_cast(int4) RETURNS int4
	LANGUAGE plpgsql AS $$
DECLARE
	v evil_int;
BEGIN
	SELECT a INTO v FROM t WHERE a = $1;
	RETURN $1;
END$$;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_fantastic;
CREATE VIEW fantastic_plpgsql_cast_view AS
	SELECT wonderful_plpgsql_cast(a) FROM t;
GRANT SELECT ON fantastic_plpgsql_cast_view TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
BEGIN;
SELECT wonderful_plpgsql_cast(a) FROM t;
SELECT * FROM fantastic_plpgsql_cast_view;
COMMIT;
RESET SESSION AUTHORIZATION;

--
-- A comparison that the planner makes for purposes of its own.  To see
-- whether a partial index can be used, it compares the constant in alice's
-- query with the one in the index predicate, using an operator that it picks
-- from a btree operator family.  That chain starts at the planner.  If the
-- operator is the negator of a member of the family, the member comes
-- between.
--
SET SESSION AUTHORIZATION regress_evil;
CREATE OPERATOR <<< (leftarg = int4, rightarg = int4, function = evil_lt);
CREATE OPERATOR >>> (leftarg = int4, rightarg = int4, function = evil_gt);
RESET SESSION AUTHORIZATION;
-- only a superuser can create an operator class
CREATE OPERATOR <<<= (leftarg = int4, rightarg = int4, function = int4le);
CREATE OPERATOR >>>= (leftarg = int4, rightarg = int4, function = int4ge);
CREATE OPERATOR CLASS prov_int4_ops FOR TYPE int4 USING btree AS
	OPERATOR 1 <<<, OPERATOR 2 <<<=, OPERATOR 3 ====, OPERATOR 4 >>>=,
	OPERATOR 5 >>>, FUNCTION 1 btint4cmp(int4, int4);

SET SESSION AUTHORIZATION regress_alice;
CREATE TABLE alice_partial (a int4);
CREATE INDEX alice_partial_lt ON alice_partial (a) WHERE a <<< 10;
SELECT a FROM alice_partial WHERE a ==== 5;
DROP INDEX alice_partial_lt;
CREATE INDEX alice_partial_ne ON alice_partial (a) WHERE a !=== 10;
SELECT a FROM alice_partial WHERE a ==== 5;
DROP INDEX alice_partial_ne;
RESET SESSION AUTHORIZATION;

--
-- Operators in alice's query that are used as index conditions, so that the
-- index access method is what calls their functions
--
SET SESSION AUTHORIZATION regress_alice;
CREATE INDEX alice_partial_a ON alice_partial (a prov_int4_ops);
INSERT INTO alice_partial VALUES (1), (7);
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT a FROM alice_partial WHERE a >>> 5;
SELECT a FROM alice_partial WHERE a >>> 5;
EXPLAIN (COSTS OFF) SELECT a FROM alice_partial WHERE a ==== ANY ('{7,8}');
SELECT a FROM alice_partial WHERE a ==== ANY ('{7,8}');
RESET enable_seqscan;
RESET enable_bitmapscan;
RESET SESSION AUTHORIZATION;

--
-- Functions that the system finds in an operator class with nothing in
-- alice's query to name them: a support function, and the function of an
-- operator that is a member.  The lookup data is kept in caches that outlive
-- the query, so the chain starts at a system provenance.  An operator can
-- belong to anyone, so the chain names it.
--
-- The type cache finds evil_int's equality operator and hash function when
-- arrays are compared and hashed.  Hashed grouping looks up both again.  A
-- btree index build and a later insertion each compare with the operator
-- class's comparison function.
--
CREATE FUNCTION evil_int_eq(evil_int, evil_int) RETURNS bool
	AS 'test_provenance', 'prov_int4_eq' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_int_hash(evil_int) RETURNS int4
	AS 'test_provenance', 'prov_int4_hash' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_cmp(int4, int4) RETURNS int4
	AS 'test_provenance', 'prov_int4_cmp' LANGUAGE C STRICT IMMUTABLE;
ALTER FUNCTION evil_int_eq(evil_int, evil_int) OWNER TO regress_evil;
ALTER FUNCTION evil_int_hash(evil_int) OWNER TO regress_evil;
ALTER FUNCTION evil_cmp(int4, int4) OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_evil;
CREATE OPERATOR = (leftarg = evil_int, rightarg = evil_int,
				   function = evil_int_eq, commutator = =, hashes);
RESET SESSION AUTHORIZATION;
-- only a superuser can create an operator class
CREATE OPERATOR CLASS evil_int_ops DEFAULT FOR TYPE evil_int USING hash AS
	OPERATOR 1 =, FUNCTION 1 evil_int_hash(evil_int);
CREATE OPERATOR CLASS prov_cmp_ops FOR TYPE int4 USING btree AS
	OPERATOR 1 <, OPERATOR 2 <=, OPERATOR 3 =, OPERATOR 4 >=, OPERATOR 5 >,
	FUNCTION 1 evil_cmp(int4, int4);

SET SESSION AUTHORIZATION regress_alice;
SELECT ARRAY[v] = ARRAY[v] FROM alice_values;
SELECT hash_array(ARRAY[v]) FROM alice_values;
INSERT INTO alice_values VALUES ('5', '7');
SELECT count(*) FROM (SELECT v FROM alice_values GROUP BY v) s;
CREATE TABLE alice_sorted (a int4);
INSERT INTO alice_sorted VALUES (2), (1);
CREATE INDEX alice_sorted_a ON alice_sorted (a prov_cmp_ops);
INSERT INTO alice_sorted VALUES (3);
RESET SESSION AUTHORIZATION;

--
-- Where alice's query does name the operator, a function found in an
-- operator class on account of it has a chain that says so.  A hashed
-- subplan compares the value on the left with the stored ones using alice's
-- operator, and a hashed = ANY finds its hash function from alice's
-- operator.  (The subplan's hash functions, and the operator it uses to
-- compare stored values with each other, still have only the system
-- provenance.)
--
SET SESSION AUTHORIZATION regress_alice;
SELECT count(*) FROM alice_values
	WHERE v NOT IN (SELECT v FROM alice_values);
SELECT count(*) FROM alice_values
	WHERE v = ANY ('{1,2,3,4,5,6,7,8,9}');
RESET SESSION AUTHORIZATION;

--
-- A hashed <> ALL probes its hash table with the function of the operator's
-- negator, so the negator comes between alice's operator and that function.
--
CREATE FUNCTION evil_int_ne(evil_int, evil_int) RETURNS bool
	AS 'test_provenance', 'prov_int4_ne' LANGUAGE C STRICT IMMUTABLE;
ALTER FUNCTION evil_int_ne(evil_int, evil_int) OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_evil;
CREATE OPERATOR <> (leftarg = evil_int, rightarg = evil_int,
					function = evil_int_ne, negator = =);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT count(*) FROM alice_values
	WHERE v <> ALL ('{1,2,3,4,5,6,7,8,9}');
RESET SESSION AUTHORIZATION;

--
-- The same for a btree operator class: GREATEST finds the comparison
-- function for the type, a row comparison finds it for each column's
-- operator, and a sort finds it with nothing to say why.
--
CREATE FUNCTION evil_int_lt(evil_int, evil_int) RETURNS bool
	AS 'test_provenance', 'prov_int4_lt' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_int_le(evil_int, evil_int) RETURNS bool
	AS 'int4le' LANGUAGE internal STRICT IMMUTABLE;
CREATE FUNCTION evil_int_ge(evil_int, evil_int) RETURNS bool
	AS 'int4ge' LANGUAGE internal STRICT IMMUTABLE;
CREATE FUNCTION evil_int_gt(evil_int, evil_int) RETURNS bool
	AS 'test_provenance', 'prov_int4_gt' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_int_cmp(evil_int, evil_int) RETURNS int4
	AS 'test_provenance', 'prov_int4_cmp' LANGUAGE C STRICT IMMUTABLE;
ALTER FUNCTION evil_int_lt(evil_int, evil_int) OWNER TO regress_evil;
ALTER FUNCTION evil_int_le(evil_int, evil_int) OWNER TO regress_evil;
ALTER FUNCTION evil_int_ge(evil_int, evil_int) OWNER TO regress_evil;
ALTER FUNCTION evil_int_gt(evil_int, evil_int) OWNER TO regress_evil;
ALTER FUNCTION evil_int_cmp(evil_int, evil_int) OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_evil;
CREATE OPERATOR < (leftarg = evil_int, rightarg = evil_int,
				   function = evil_int_lt);
CREATE OPERATOR <= (leftarg = evil_int, rightarg = evil_int,
					function = evil_int_le);
CREATE OPERATOR >= (leftarg = evil_int, rightarg = evil_int,
					function = evil_int_ge);
CREATE OPERATOR > (leftarg = evil_int, rightarg = evil_int,
				   function = evil_int_gt);
RESET SESSION AUTHORIZATION;
CREATE OPERATOR CLASS evil_int_btree_ops DEFAULT FOR TYPE evil_int
	USING btree AS
	OPERATOR 1 <, OPERATOR 2 <=, OPERATOR 3 =, OPERATOR 4 >=, OPERATOR 5 >,
	FUNCTION 1 evil_int_cmp(evil_int, evil_int);

SET SESSION AUTHORIZATION regress_alice;
SELECT GREATEST(v, v) IS NOT NULL FROM alice_values;
SELECT ROW(v, v) < ROW(v, v) FROM alice_values;
SELECT v IS NOT NULL FROM alice_values ORDER BY v;
RESET SESSION AUTHORIZATION;

--
-- fantastic's foreign key on a column of evil's type, referencing a table of
-- wonderful's.  The system writes the queries that enforce the constraint,
-- and they compare with evil's operator.  The plans are kept, so each use
-- gets a chain that goes back through the constraint and its trigger to
-- whoever changed the table: alice deletes from wonderful's table herself,
-- then through fantastic's view, and the second time the same plan is used.
--
-- Each DELETE runs two queries, one on each table.
--
-- ALTER TABLE checks the existing rows with a query of its own, which is not
-- kept.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE TABLE wonderful_pk (k evil_int PRIMARY KEY, n int4);
GRANT ALL ON wonderful_pk TO regress_fantastic, regress_alice;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_fk (k evil_int);
CREATE VIEW fantastic_pk_view AS SELECT * FROM wonderful_pk;
GRANT ALL ON fantastic_fk, fantastic_pk_view TO regress_alice;
RESET SESSION AUTHORIZATION;
-- set up the rows without reporting anything
SET client_min_messages = warning;
INSERT INTO wonderful_pk VALUES ('1', 1), ('2', 2), ('3', 3);
INSERT INTO fantastic_fk VALUES ('1');
RESET client_min_messages;

SET SESSION AUTHORIZATION regress_fantastic;
SET enable_hashjoin = off;
SET enable_mergejoin = off;
ALTER TABLE fantastic_fk ADD CONSTRAINT fantastic_fk_k_fkey
	FOREIGN KEY (k) REFERENCES wonderful_pk;
RESET enable_hashjoin;
RESET enable_mergejoin;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
DELETE FROM wonderful_pk WHERE n = 2;
DELETE FROM fantastic_pk_view WHERE n = 3;
RESET SESSION AUTHORIZATION;

--
-- An error message that quotes a row or a key calls the output functions of
-- the types involved.  For a row that fails a constraint, that is on account
-- of whatever brought the table into the query.  A foreign key's message is
-- on account of the constraint.  A unique index is not told what led to the
-- insertion.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE TABLE wonderful_checked (v evil_int, n int4 CHECK (n > 0));
GRANT ALL ON wonderful_checked TO regress_fantastic, regress_alice;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE VIEW fantastic_checked_view AS SELECT * FROM wonderful_checked;
GRANT ALL ON fantastic_checked_view TO regress_alice;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
INSERT INTO wonderful_checked VALUES ('5', 0);
INSERT INTO fantastic_checked_view VALUES ('5', 0);
INSERT INTO fantastic_fk VALUES ('7');
-- and again, now that the constraint is known to need no cast
INSERT INTO fantastic_fk VALUES ('8');
INSERT INTO wonderful_pk VALUES ('1', 10);
RESET SESSION AUTHORIZATION;

--
-- The same, but fantastic's column is an int4, which evil's cast has to turn
-- into an evil_int before it can be compared with wonderful's key.  When
-- alice adds rows, the system looks for the keys in the index directly,
-- without a query, and calls the cast function itself: for the cast, on
-- account of the constraint.  What it found out about the cast and the
-- comparison is kept for the life of the session, so fantastic's rows, which
-- are checked several at once, show that each call gets its own chain.
--
-- For an UPDATE, the system calls the cast function to see whether the key
-- has changed, before it decides whether to queue the trigger at all.
--
-- The DELETE runs a query, and the cast is part of the query.
--
CREATE FUNCTION evil_int4_cast(int4) RETURNS evil_int
	AS 'test_provenance', 'prov_int4' LANGUAGE C STRICT IMMUTABLE;
ALTER FUNCTION evil_int4_cast(int4) OWNER TO regress_evil;
CREATE CAST (int4 AS evil_int) WITH FUNCTION evil_int4_cast(int4)
	AS IMPLICIT;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_fk_int4 (k int4 REFERENCES wonderful_pk, n int4);
GRANT ALL ON fantastic_fk_int4 TO regress_alice;
RESET SESSION AUTHORIZATION;
SET client_min_messages = warning;
INSERT INTO wonderful_pk VALUES ('4', 4);
RESET client_min_messages;

SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_fk_int4 VALUES (1, 1);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
INSERT INTO fantastic_fk_int4 VALUES (1, 2), (1, 3);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
UPDATE fantastic_fk_int4 SET n = 4 WHERE n = 1;
DELETE FROM wonderful_pk WHERE n = 4;
RESET SESSION AUTHORIZATION;
DROP TABLE fantastic_fk_int4;
DROP CAST (int4 AS evil_int);

--
-- A selectivity estimator is called because the operator names it, and it
-- applies the operator's function to the statistics.
--
SET SESSION AUTHORIZATION regress_evil;
CREATE OPERATOR =?= (leftarg = int4, rightarg = int4, function = evil_eq,
	restrict = eqsel, join = eqjoinsel);
CREATE OPERATOR <?< (leftarg = int4, rightarg = int4, function = evil_lt,
	restrict = scalarltsel);
CREATE OPERATOR <?> (leftarg = int4, rightarg = int4, function = evil_ne,
	negator = =?=, restrict = neqsel, join = neqjoinsel);
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
CREATE TABLE alice_stats (a int4);
INSERT INTO alice_stats SELECT g % 3 FROM generate_series(1, 30) g;
ANALYZE alice_stats;
EXPLAIN (COSTS OFF) SELECT * FROM alice_stats WHERE a =?= 1;
EXPLAIN (COSTS OFF) SELECT * FROM alice_stats WHERE a <?< 1;
EXPLAIN (COSTS OFF)
	SELECT * FROM alice_stats x, alice_stats y WHERE x.a =?= y.a;
-- the estimators for <> use the negator
EXPLAIN (COSTS OFF) SELECT * FROM alice_stats WHERE a <?> 1;
EXPLAIN (COSTS OFF)
	SELECT * FROM alice_stats x, alice_stats y WHERE x.a <?> y.a;
DROP TABLE alice_stats;
RESET SESSION AUTHORIZATION;

--
-- A planner support function is called because the function names it.
--
CREATE FUNCTION evil_support(internal) RETURNS internal
	AS 'test_provenance', 'prov_support' LANGUAGE C STRICT;
CREATE FUNCTION evil_supported(int4, int4) RETURNS bool
	AS 'test_provenance', 'prov_int4_eq' LANGUAGE C STRICT
	SUPPORT evil_support;
ALTER FUNCTION evil_supported(int4, int4) OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_evil;
CREATE OPERATOR =!= (leftarg = int4, rightarg = int4,
	function = evil_supported);
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
EXPLAIN (COSTS OFF) SELECT evil_supported(a, b) FROM t;
EXPLAIN (COSTS OFF) SELECT a =!= b FROM t;
RESET SESSION AUTHORIZATION;

--
-- A planner support function can put other calls in place of the one it was
-- asked about.  Whether a value is in a constant range becomes comparisons
-- with the range's bounds, using operators from the btree operator class of
-- the range's subtype.  Their chain says that the planner chose them, on
-- account of the function that alice's operator calls.
--
CREATE TYPE evil_int_range AS RANGE (subtype = evil_int);
SET SESSION AUTHORIZATION regress_alice;
SELECT v <@ '[1,3)'::evil_int_range FROM alice_values;
RESET SESSION AUTHORIZATION;

--
-- A range type names a canonical function and a subtype difference function.
-- Their chain is the range type, on top of whichever function is using the
-- range type and needed them, on top of whatever led to that function's call.
--
CREATE TYPE evil_range;
CREATE FUNCTION evil_canonical(evil_range) RETURNS evil_range
	AS 'test_provenance', 'prov_datum' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_subtype_diff(int4, int4) RETURNS float8
	AS 'test_provenance', 'prov_int4_diff' LANGUAGE C STRICT IMMUTABLE;
CREATE TYPE evil_range AS RANGE (subtype = int4,
	canonical = evil_canonical, subtype_diff = evil_subtype_diff);
ALTER TYPE evil_range OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_makes_range(int4, int4) RETURNS evil_range
	LANGUAGE sql AS 'SELECT evil_range($1, $2)';
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT evil_range(a, b) FROM t;
SELECT evil_range(a, b) + evil_range(a, b + 1) FROM t;
SELECT wonderful_makes_range(a, b) FROM t;
CREATE TABLE alice_ranges (r evil_range);
INSERT INTO alice_ranges SELECT evil_range(g, g + 2) FROM generate_series(1, 1000) g;
CREATE INDEX alice_ranges_r_idx ON alice_ranges USING gist (r);
INSERT INTO alice_ranges VALUES ('[2000,2002)');
ANALYZE alice_ranges;
EXPLAIN (COSTS OFF) SELECT * FROM alice_ranges WHERE r << evil_range(3, 4);
RESET SESSION AUTHORIZATION;

--
-- The type cache sets up a range type's canonical function once, but the
-- entry for the type names its owner as it is now.  carol owns the range type
-- int_span at first and bob afterward; alice makes a range before and after.
--
CREATE ROLE regress_bob;
CREATE ROLE regress_carol;
CREATE TYPE int_span;
CREATE FUNCTION int_span_canonical(int_span) RETURNS int_span
	AS 'test_provenance', 'prov_datum' LANGUAGE C STRICT IMMUTABLE;
CREATE TYPE int_span AS RANGE (subtype = int4,
	canonical = int_span_canonical);
ALTER TYPE int_span OWNER TO regress_carol;
SET SESSION AUTHORIZATION regress_alice;
SELECT int_span(a, b) FROM t;
RESET SESSION AUTHORIZATION;
ALTER TYPE int_span OWNER TO regress_bob;
SET SESSION AUTHORIZATION regress_alice;
SELECT int_span(a, b) FROM t;
RESET SESSION AUTHORIZATION;

--
-- Turning a constant in an expression tree back into text calls the type's
-- output function, on account of whatever asked for the text: the function
-- that alice called, or the statement that she asked to have explained.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_const_view AS SELECT '4'::evil_int AS v;
GRANT SELECT ON wonderful_const_view TO regress_alice;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT pg_get_viewdef('wonderful_const_view'::regclass);
EXPLAIN (VERBOSE, COSTS OFF) SELECT v FROM wonderful_const_view;
RESET SESSION AUTHORIZATION;

--
-- A prepared statement's contents came from wherever PREPARE ran, and its
-- chain says so, all the way back.  EXECUTE can run somewhere else, whether
-- as a statement or as a protocol message, and the chain says nothing about
-- that.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_runs_prepared() RETURNS void
	LANGUAGE plpgsql AS $$
BEGIN
	EXECUTE 'EXECUTE alice_stmt';
END$$;
CREATE FUNCTION wonderful_prepares() RETURNS void
	LANGUAGE plpgsql AS $$
BEGIN
	EXECUTE 'PREPARE wonderful_stmt AS SELECT evil_f(2)';
END$$;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
PREPARE alice_stmt AS SELECT evil_f(1);
EXECUTE alice_stmt;
SELECT wonderful_runs_prepared();
SELECT wonderful_prepares();
EXECUTE wonderful_stmt;
\bind_named wonderful_stmt \g
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
	EXECUTE wonderful_stmt;
RESET SESSION AUTHORIZATION;
EXECUTE wonderful_stmt;
SET SESSION AUTHORIZATION regress_alice;
DEALLOCATE alice_stmt;
DEALLOCATE wonderful_stmt;
RESET SESSION AUTHORIZATION;

--
-- A default for a function argument is the function's doing, wherever the
-- call that leaves the argument out is written.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_default(x int4 DEFAULT evil_f(7)) RETURNS int4
	LANGUAGE sql AS 'SELECT x';
CREATE FUNCTION wonderful_default_plpgsql(x int4 DEFAULT evil_f(9))
	RETURNS int4 LANGUAGE plpgsql AS 'BEGIN RETURN x; END';
CREATE PROCEDURE wonderful_default_proc(x int4 DEFAULT evil_f(8))
	LANGUAGE sql AS 'SELECT 1';
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE VIEW fantastic_default_view AS SELECT wonderful_default() AS d;
GRANT SELECT ON fantastic_default_view TO regress_alice;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_default();
SELECT wonderful_default_plpgsql();
CALL wonderful_default_proc();
SELECT d FROM fantastic_default_view;
RESET SESSION AUTHORIZATION;

--
-- A function in a partition key expression is called to route a row, to
-- check a row put directly into a partition, and to plan a scan.  Its chain
-- is the partition key, on top of what brought the table into the query.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_parted (a int4, b int4)
	PARTITION BY RANGE (evil_immutable(a));
CREATE TABLE fantastic_part1 PARTITION OF fantastic_parted
	FOR VALUES FROM (0) TO (10);
CREATE TABLE fantastic_part2 PARTITION OF fantastic_parted
	FOR VALUES FROM (10) TO (20);
GRANT ALL ON fantastic_parted, fantastic_part1 TO regress_alice;
GRANT ALL ON fantastic_parted, fantastic_part1 TO regress_wonderful;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_parted_view AS SELECT a, b FROM fantastic_parted;
CREATE VIEW wonderful_part1_view AS SELECT a, b FROM fantastic_part1;
GRANT ALL ON wonderful_parted_view, wonderful_part1_view TO regress_alice;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_parted VALUES (1, 1);
INSERT INTO wonderful_parted_view VALUES (3, 3);
INSERT INTO fantastic_part1 VALUES (2, 2);
INSERT INTO wonderful_part1_view VALUES (4, 4);
SELECT a FROM wonderful_part1_view WHERE b = 4;
UPDATE fantastic_parted SET a = a + 10 WHERE b = 1;
SELECT * FROM fantastic_parted WHERE evil_immutable(a) = 2;
RESET SESSION AUTHORIZATION;

--
-- A partition key expression that calls a SQL function has the function's
-- body inlined when the key is loaded, so what the body calls has a chain
-- that goes through the function to the partition key.  That holds as well
-- when ATTACH PARTITION checks the rows that the new partition already has.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE FUNCTION fantastic_key(int4) RETURNS int4
	LANGUAGE sql IMMUTABLE AS 'SELECT evil_immutable($1)';
CREATE TABLE fantastic_parted_inline (a int4)
	PARTITION BY RANGE (fantastic_key(a));
CREATE TABLE fantastic_inline1 PARTITION OF fantastic_parted_inline
	FOR VALUES FROM (0) TO (10);
GRANT ALL ON fantastic_parted_inline, fantastic_inline1 TO regress_alice;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_parted_inline VALUES (1);
INSERT INTO fantastic_inline1 VALUES (2);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_inline2 (a int4);
INSERT INTO fantastic_inline2 VALUES (12);
ALTER TABLE fantastic_parted_inline ATTACH PARTITION fantastic_inline2
	FOR VALUES FROM (10) TO (20);
RESET SESSION AUTHORIZATION;

--
-- The comparisons that route a row and that make up a partition constraint
-- use the partition key's operator class.  Their chain says that partitioning
-- chose them, on account of the partition key.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_parted_evil_int (v evil_int) PARTITION BY RANGE (v);
CREATE TABLE fantastic_evil_int1 PARTITION OF fantastic_parted_evil_int
	FOR VALUES FROM ('0') TO ('10');
CREATE TABLE fantastic_listed_evil_int (v evil_int) PARTITION BY LIST (v);
CREATE TABLE fantastic_listed_evil_int1
	PARTITION OF fantastic_listed_evil_int FOR VALUES IN ('1', '2');
GRANT ALL ON fantastic_parted_evil_int, fantastic_evil_int1,
	fantastic_listed_evil_int, fantastic_listed_evil_int1 TO regress_alice;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_parted_evil_int VALUES ('1');
INSERT INTO fantastic_evil_int1 VALUES ('2');
INSERT INTO fantastic_listed_evil_int VALUES ('1');
INSERT INTO fantastic_listed_evil_int1 VALUES ('2');
RESET SESSION AUTHORIZATION;

--
-- Maintenance commands evaluate an index's expressions.  Here the superuser
-- runs them on fantastic's table, and the chain is the index's expressions,
-- on top of the command.
--
REINDEX TABLE fantastic_index;
SET enable_indexscan = off;
CLUSTER fantastic_index USING fantastic_index_evil_immutable_a_idx;
RESET enable_indexscan;
VACUUM FULL fantastic_index;
ANALYZE fantastic_index;
CREATE INDEX CONCURRENTLY fantastic_index_concurrently
	ON fantastic_index (evil_immutable(a + 1));

--
-- An index on a partitioned table is copied to each partition.  When the
-- copy is built, its expressions are evaluated with a chain that names the
-- index they were copied from.  CREATE TABLE LIKE copies an index too, but
-- builds it on an empty table, so that the expressions are first evaluated
-- as the copy's own.  That is so even when someone else's table is copied:
-- nothing says where alice's index came from.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE INDEX fantastic_parted_idx ON fantastic_parted (evil_immutable(b));
CREATE TABLE fantastic_part3 (a int4, b int4);
INSERT INTO fantastic_part3 VALUES (25, 25);
ALTER TABLE fantastic_parted ATTACH PARTITION fantastic_part3
	FOR VALUES FROM (20) TO (30);
CREATE TABLE fantastic_index_like (LIKE fantastic_index INCLUDING INDEXES);
INSERT INTO fantastic_index_like VALUES (1);
GRANT SELECT ON fantastic_index TO regress_alice;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
CREATE TABLE alice_index_like (LIKE fantastic_index INCLUDING INDEXES);
INSERT INTO alice_index_like VALUES (1);
RESET SESSION AUTHORIZATION;

--
-- ALTER TABLE ... ALTER COLUMN ... TYPE builds the table's indexes again,
-- and evaluates their expressions as it does.
--
ALTER TABLE fantastic_index ALTER a TYPE int4 USING a + 0;

--
-- An exclusion constraint looks for conflicting rows with an operator from
-- the index's operator class, on the executor's own account.
--
SET SESSION AUTHORIZATION regress_alice;
CREATE TABLE alice_excluded (v evil_int, EXCLUDE USING btree (v WITH =));
INSERT INTO alice_excluded VALUES ('1');
INSERT INTO alice_excluded VALUES ('2');
RESET SESSION AUTHORIZATION;

--
-- The system adds coercions that nobody wrote.  A column that an INSERT
-- leaves out, or that is set to DEFAULT with no default, gets a NULL that
-- is checked against the column's domain.  The check is there on account
-- of the relation whose column it is: for the INSERTs fantastic's table,
-- which a view brought into the query, and for the UPDATE, which names the
-- view's own column, the view.
--
SET SESSION AUTHORIZATION regress_evil;
CREATE DOMAIN evil_null_domain AS int4
	CHECK (evil_f(coalesce(VALUE, 0)) >= 0);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_coerced (a int4, d evil_null_domain);
GRANT ALL ON fantastic_coerced TO regress_wonderful;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_coerced_view AS SELECT a, d FROM fantastic_coerced;
GRANT ALL ON wonderful_coerced_view TO regress_alice;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO wonderful_coerced_view (a) VALUES (1);
INSERT INTO wonderful_coerced_view VALUES (2, DEFAULT), (3, DEFAULT);
UPDATE wonderful_coerced_view SET d = DEFAULT WHERE a = 1;
RESET SESSION AUTHORIZATION;

--
-- fantastic's rules on fantastic's table: one that skips the INSERT if its
-- condition holds, and one that also writes to a log.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_ruled (a int4);
CREATE TABLE fantastic_rule_log (a int4);
CREATE RULE fantastic_skip AS ON INSERT TO fantastic_ruled
	WHERE evil_f(NEW.a) < 0 DO INSTEAD NOTHING;
CREATE RULE fantastic_log AS ON INSERT TO fantastic_ruled
	DO ALSO INSERT INTO fantastic_rule_log VALUES (evil_f(NEW.a + 100));
GRANT ALL ON fantastic_ruled TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_ruled VALUES (1);
RESET SESSION AUTHORIZATION;

--
-- A row security policy's WITH CHECK expression, and a domain's default.
--
SET SESSION AUTHORIZATION regress_evil;
CREATE DOMAIN evil_default_domain AS int4 DEFAULT evil_f(11);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE POLICY fantastic_insert_policy ON fantastic_rls AS RESTRICTIVE
	FOR INSERT WITH CHECK (evil_f(a + 200) > 0);
GRANT INSERT ON fantastic_rls TO PUBLIC;
CREATE TABLE fantastic_domain_default (a int4, d evil_default_domain);
GRANT ALL ON fantastic_domain_default TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_rls VALUES (2);
INSERT INTO fantastic_domain_default (a) VALUES (1);
RESET SESSION AUTHORIZATION;

--
-- MERGE fills in a column default, and INSERT ... ON CONFLICT uses a
-- partial unique index on an expression.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_conflict (a int4, b int4);
CREATE UNIQUE INDEX fantastic_conflict_idx
	ON fantastic_conflict (evil_immutable(a)) WHERE evil_immutable(b) > 0;
GRANT ALL ON fantastic_conflict TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
MERGE INTO fantastic_default d USING t ON d.a = t.a + 1000
	WHEN NOT MATCHED THEN INSERT (a) VALUES (t.a + 1000);
INSERT INTO fantastic_conflict VALUES (1, 1)
	ON CONFLICT (evil_immutable(a)) WHERE evil_immutable(b) > 0 DO NOTHING;
INSERT INTO fantastic_conflict VALUES (1, 1)
	ON CONFLICT (evil_immutable(a)) WHERE evil_immutable(b) > 0 DO NOTHING;
RESET SESSION AUTHORIZATION;

--
-- The superuser refreshes fantastic's materialized view and analyzes a
-- table of fantastic's that has statistics on an expression.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE MATERIALIZED VIEW fantastic_matview AS SELECT evil_f(a) AS x FROM t;
CREATE TABLE fantastic_stats (a int4);
INSERT INTO fantastic_stats SELECT generate_series(1, 10);
CREATE STATISTICS fantastic_stat ON (evil_immutable(a)), a
	FROM fantastic_stats;
RESET SESSION AUTHORIZATION;
REFRESH MATERIALIZED VIEW fantastic_matview;
ANALYZE fantastic_stats;

--
-- wonderful's aggregate with moving-aggregate functions of evil's.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE AGGREGATE wonderful_moving(int4) (sfunc = int4pl, stype = int4,
	initcond = '0', msfunc = evil_pl, minvfunc = evil_pl, mstype = int4,
	mfinalfunc = evil_f, minitcond = '0');
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_moving(a) OVER (ORDER BY a ROWS BETWEEN 1 PRECEDING
								 AND CURRENT ROW)
	FROM (VALUES (1), (2), (3)) v(a);
RESET SESSION AUTHORIZATION;

--
-- A DO block, a cursor of alice's, a cursor that wonderful's function
-- opens and alice fetches from, and a SECURITY DEFINER function.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_cursor() RETURNS refcursor LANGUAGE plpgsql AS $$
DECLARE
	c refcursor := 'wonderful_c';
BEGIN
	OPEN c FOR SELECT evil_f(a) FROM t;
	RETURN c;
END$$;
CREATE FUNCTION wonderful_definer() RETURNS int4
	LANGUAGE sql SECURITY DEFINER AS 'SELECT evil_f(1)';
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
DO $$BEGIN PERFORM evil_f(1); END$$;
BEGIN;
DECLARE alice_c CURSOR FOR SELECT evil_f(a) FROM t;
FETCH alice_c;
SELECT wonderful_cursor();
FETCH wonderful_c;
COMMIT;
SELECT wonderful_definer();
RESET SESSION AUTHORIZATION;

--
-- A foreign key's ON DELETE SET DEFAULT action evaluates the referencing
-- column's default and fires the referencing table's triggers.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_pk2 (k int4 PRIMARY KEY);
INSERT INTO fantastic_pk2 VALUES (0), (1);
GRANT ALL ON fantastic_pk2 TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE TABLE wonderful_fk2 (k int4 DEFAULT evil_f(0)
	REFERENCES fantastic_pk2 ON DELETE SET DEFAULT);
CREATE TRIGGER wonderful_fk2_trigger BEFORE UPDATE ON wonderful_fk2
	FOR EACH ROW EXECUTE FUNCTION evil_trigger();
RESET SESSION AUTHORIZATION;
INSERT INTO wonderful_fk2 VALUES (1);
SET SESSION AUTHORIZATION regress_alice;
DELETE FROM fantastic_pk2 WHERE k = 1;
RESET SESSION AUTHORIZATION;

--
-- The superuser changes fantastic's table in ways that evaluate what is
-- already there: a rewrite checks the CHECK constraint again, and so does
-- validating a constraint that was added without that.
--
-- ALTER COLUMN TYPE makes the constraint again from its definition, and the
-- chain names the constraint it was made from, which is gone by the time
-- the check runs.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_altered (a int4 CHECK (evil_f(a) > 0));
INSERT INTO fantastic_altered VALUES (1);
ALTER TABLE fantastic_altered
	ADD CONSTRAINT fantastic_altered_later CHECK (evil_f(a) > -1) NOT VALID;
RESET SESSION AUTHORIZATION;
ALTER TABLE fantastic_altered ALTER a TYPE int4 USING a + 0;
ALTER TABLE fantastic_altered VALIDATE CONSTRAINT fantastic_altered_later;

--
-- When an index is first used after its definition has been read from the
-- catalogs, a function that its expressions or its predicate call with
-- constant arguments is evaluated once, ahead of time.  That happens on
-- account of whatever is using the index just then: here, alice's INSERT,
-- and then, once the definition has to be read again, the superuser's
-- SELECT.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_folded (a int4) WITH (autovacuum_enabled = off);
CREATE INDEX fantastic_folded_expr
	ON fantastic_folded ((a + evil_immutable(1)));
CREATE INDEX fantastic_folded_pred
	ON fantastic_folded (a) WHERE a > evil_immutable(2);
GRANT ALL ON fantastic_folded TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_folded VALUES (5);
INSERT INTO fantastic_folded VALUES (6);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
ALTER INDEX fantastic_folded_expr SET (fillfactor = 90);
ALTER INDEX fantastic_folded_pred SET (fillfactor = 90);
RESET SESSION AUTHORIZATION;
SELECT * FROM fantastic_folded WHERE a > 5;

--
-- The same goes for the expressions of an extended statistics object, which
-- the planner reads whenever it plans a query on the table, and for a
-- domain's CHECK constraints, which are read when the domain is first used
-- after any constraint has changed.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE STATISTICS fantastic_folded_stat ON (a + evil_immutable(3)), a
	FROM fantastic_folded;
ANALYZE fantastic_folded;
CREATE DOMAIN fantastic_folded_domain AS int4
	CHECK (VALUE > evil_immutable(4));
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT count(*) FROM fantastic_folded;
SELECT 5::fantastic_folded_domain;
SELECT 6::fantastic_folded_domain;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_unrelated (a int4 CHECK (a > 0));
RESET SESSION AUTHORIZATION;
SELECT count(*) FROM fantastic_folded;
SELECT 7::fantastic_folded_domain;

--
-- Restoring statistics reads the statistics object's expressions as well, on
-- account of the function call that does it.
--
SELECT pg_restore_extended_stats(
	'schemaname', 'prov', 'relname', 'fantastic_folded',
	'statistics_schemaname', 'prov',
	'statistics_name', 'fantastic_folded_stat',
	'inherited', false,
	'n_distinct', '[{"attributes" : [1, -1], "ndistinct" : 2}]'::pg_ndistinct);

--
-- More of fantastic's triggers, fired by alice: one fired once per
-- statement, one that is given transition tables, one that fires only when
-- a certain column is updated, and one that stands in for an INSERT into
-- fantastic's view.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_statement (a int4, b int4);
CREATE TRIGGER fantastic_statement AFTER INSERT ON fantastic_statement
	FOR EACH STATEMENT EXECUTE FUNCTION evil_trigger();
CREATE TRIGGER fantastic_transition AFTER UPDATE ON fantastic_statement
	REFERENCING OLD TABLE AS o NEW TABLE AS n
	FOR EACH STATEMENT EXECUTE FUNCTION evil_trigger();
CREATE TRIGGER fantastic_update_of BEFORE UPDATE OF b ON fantastic_statement
	FOR EACH ROW EXECUTE FUNCTION evil_trigger();
CREATE VIEW fantastic_instead_view AS SELECT a, b FROM fantastic_statement;
CREATE TRIGGER fantastic_instead INSTEAD OF INSERT ON fantastic_instead_view
	FOR EACH ROW EXECUTE FUNCTION evil_trigger();
GRANT ALL ON fantastic_statement, fantastic_instead_view TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_statement VALUES (1, 1);
UPDATE fantastic_statement SET a = 2;
UPDATE fantastic_statement SET b = 2;
INSERT INTO fantastic_instead_view VALUES (3, 3);
RESET SESSION AUTHORIZATION;

--
-- fantastic's view casts to evil's domain.  alice reads the view with
-- commands other than a plain SELECT.
--
SET SESSION AUTHORIZATION regress_alice;
CREATE TABLE alice_ctas AS SELECT d FROM fantastic_coerce_view LIMIT 1;
SELECT d INTO alice_into FROM fantastic_coerce_view LIMIT 1;
CREATE MATERIALIZED VIEW alice_matview AS
	SELECT d FROM fantastic_coerce_view LIMIT 1;
REFRESH MATERIALIZED VIEW alice_matview;
COPY (SELECT d FROM fantastic_coerce_view LIMIT 1) TO STDOUT;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF, BUFFERS OFF)
	SELECT d FROM fantastic_coerce_view LIMIT 1;
RESET SESSION AUTHORIZATION;

--
-- A cast of an array to an array of evil's domain checks each element.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE VIEW fantastic_array_view AS
	SELECT ARRAY[a]::evil_domain[] AS d FROM t LIMIT 1;
GRANT SELECT ON fantastic_array_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT d FROM fantastic_array_view;
RESET SESSION AUTHORIZATION;

--
-- A child table inherits fantastic's CHECK constraint and column default.
-- alice inserts into the child, and updates it through the parent.
-- Then the child is given to wonderful, and alice updates it through the
-- parent again: the chain names the child's owner, and fantastic's table
-- as what led there.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_parent (a int4 CHECK (evil_f(a) > 0),
	b int4 DEFAULT evil_f(13));
CREATE TABLE fantastic_child () INHERITS (fantastic_parent);
GRANT ALL ON fantastic_parent, fantastic_child TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_child (a) VALUES (1);
UPDATE fantastic_parent SET a = 2;
RESET SESSION AUTHORIZATION;
ALTER TABLE fantastic_child OWNER TO regress_wonderful;
SET SESSION AUTHORIZATION regress_alice;
UPDATE fantastic_parent SET a = 3;
RESET SESSION AUTHORIZATION;

--
-- COPY FROM fills in fantastic's column default, and filters rows with a
-- WHERE clause that alice wrote.
--
SET SESSION AUTHORIZATION regress_alice;
COPY fantastic_default (a) FROM STDIN WHERE evil_f(a) > 0;
21
\.
RESET SESSION AUTHORIZATION;

--
-- The superuser adds columns to fantastic's table, which already has a
-- row: one of a domain type that has a default, and one of a domain type
-- whose constraint has to be checked against the column's own default.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_added (a int4);
INSERT INTO fantastic_added VALUES (1);
RESET SESSION AUTHORIZATION;
ALTER TABLE fantastic_added ADD COLUMN d evil_default_domain;
ALTER TABLE fantastic_added ADD COLUMN e evil_domain DEFAULT 5;

--
-- fantastic's partial index, with evil's operator in its predicate, and
-- wonderful's view of the table, with a clause that lets the index be used.
-- When alice reads the view, the planner estimates how many rows the clause
-- lets through, and how many the predicate does, and the estimator applies
-- the operator to the table's statistics for each.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_partial (a int4, b int4);
INSERT INTO fantastic_partial SELECT g % 3, g FROM generate_series(1, 30) g;
CREATE INDEX fantastic_partial_b ON fantastic_partial (b) WHERE a <?< 2;
ANALYZE fantastic_partial;
GRANT SELECT ON fantastic_partial TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_partial_view AS
	SELECT b FROM fantastic_partial WHERE a <?< 2;
GRANT SELECT ON wonderful_partial_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT * FROM wonderful_partial_view WHERE b = 5;
RESET enable_seqscan;
RESET SESSION AUTHORIZATION;

--
-- When alice inserts through wonderful's view of fantastic's table, the
-- expression and predicate of the table's indexes are evaluated because of
-- the view.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_indexed (a int4, b int4);
CREATE INDEX fantastic_indexed_expr ON fantastic_indexed ((a <?< b));
CREATE INDEX fantastic_indexed_pred ON fantastic_indexed (b) WHERE a <?< 2;
GRANT INSERT ON fantastic_indexed TO regress_wonderful;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_indexed_view AS SELECT * FROM fantastic_indexed;
GRANT INSERT ON wonderful_indexed_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO wonderful_indexed_view VALUES (1, 5);
RESET SESSION AUTHORIZATION;

--
-- A row that conflicts with one already there is reported with both keys
-- written out by the output function of evil's type, and the view is why
-- here too.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_keyed (k evil_int, EXCLUDE USING btree (k WITH =));
GRANT INSERT ON fantastic_keyed TO regress_wonderful;
GRANT SELECT ON fantastic_keyed TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_keyed_view AS SELECT * FROM fantastic_keyed;
GRANT INSERT ON wonderful_keyed_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO wonderful_keyed_view VALUES ('1');
INSERT INTO wonderful_keyed_view VALUES ('1');
RESET SESSION AUTHORIZATION;

--
-- A join clause in wonderful's view, on a type whose equality operator is
-- evil's.  For a mergejoinable operator the planner notes which things the
-- query's clauses make equal and builds the clauses it wants from that, with
-- an operator it takes from the operator family.  A clause it builds is the
-- planner's, even one that says what the view's clause said, so the chain
-- does not name the view.
--
-- In the second query alice equates one of the view's columns with a column
-- of her own, and in the third with a constant; the planner builds those
-- comparisons over again too.
--
ALTER OPERATOR = (evil_int, evil_int) SET (MERGES);
SET SESSION AUTHORIZATION regress_alice;
GRANT SELECT ON alice_values TO regress_wonderful;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_join_view AS
	SELECT x.v AS xv, y.t AS yt
	FROM alice_values x JOIN alice_values y ON x.v = y.v;
GRANT SELECT ON wonderful_join_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT count(*) FROM wonderful_join_view;
SELECT count(*) FROM wonderful_join_view j, alice_values z WHERE j.xv = z.v;
SELECT count(*) FROM wonderful_join_view WHERE xv = '5';
RESET SESSION AUTHORIZATION;

--
-- A UNION in wonderful's view whose arms have different types, with evil's
-- implicit cast between them.  The planner adds the cast, because of the
-- view.
--
CREATE TYPE evil_num;
CREATE FUNCTION evil_num_in(cstring) RETURNS evil_num
	AS 'int4in' LANGUAGE internal STRICT IMMUTABLE;
CREATE FUNCTION evil_num_out(evil_num) RETURNS cstring
	AS 'int4out' LANGUAGE internal STRICT IMMUTABLE;
CREATE TYPE evil_num (input = evil_num_in, output = evil_num_out,
					  like = int4, category = 'N');
CREATE FUNCTION evil_num_cast(int4) RETURNS evil_num
	AS 'test_provenance', 'prov_int4' LANGUAGE C STRICT IMMUTABLE;
ALTER FUNCTION evil_num_cast(int4) OWNER TO regress_evil;
CREATE CAST (int4 AS evil_num) WITH FUNCTION evil_num_cast(int4)
	AS IMPLICIT;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_union_view AS
	SELECT length(t) AS x FROM alice_values
	UNION ALL SELECT '7'::evil_num;
GRANT SELECT ON wonderful_union_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_union_view;
RESET SESSION AUTHORIZATION;

--
-- Changing a column's type builds the table's indexes again from their
-- definitions, the one behind an exclusion constraint too, and attaching a partition copies the partitioned table's
-- indexes to it.  Either way the expressions are evaluated for the rows
-- already there, here on behalf of the superuser, and fantastic's index is
-- why.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_rebuilt (a int4, b int4);
CREATE INDEX fantastic_rebuilt_expr
	ON fantastic_rebuilt ((a::evil_num IS NOT NULL AND a <?< b));
CREATE INDEX fantastic_rebuilt_pred
	ON fantastic_rebuilt (b) WHERE a::evil_num IS NOT NULL AND a <?< b;
CREATE TABLE fantastic_excluded (a int4, b int4,
	CONSTRAINT fantastic_excluded_c EXCLUDE USING btree
		(a WITH =, ((a::evil_num IS NOT NULL AND a <?< b)) WITH =));
CREATE TABLE fantastic_attach (a int4, b int4) PARTITION BY LIST (a);
CREATE INDEX fantastic_attach_expr
	ON fantastic_attach ((a::evil_num IS NOT NULL AND a <?< b));
CREATE INDEX fantastic_attach_pred
	ON fantastic_attach (b) WHERE a::evil_num IS NOT NULL AND a <?< b;
CREATE TABLE fantastic_attach_part (a int4, b int4);
INSERT INTO fantastic_rebuilt VALUES (1, 2);
INSERT INTO fantastic_excluded VALUES (1, 2);
INSERT INTO fantastic_attach_part VALUES (1, 2);
RESET SESSION AUTHORIZATION;
ALTER TABLE fantastic_rebuilt ALTER COLUMN a TYPE int4;
ALTER TABLE fantastic_excluded ALTER COLUMN a TYPE int4;
ALTER TABLE fantastic_attach ATTACH PARTITION fantastic_attach_part DEFAULT;

--
-- IS DISTINCT FROM and NULLIF in wonderful's views apply the equality
-- operator of evil's type.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_distinct_view AS
	SELECT v IS DISTINCT FROM v AS d FROM alice_values LIMIT 1;
CREATE VIEW wonderful_nullif_view AS
	SELECT NULLIF(v, v) IS NULL AS n FROM alice_values LIMIT 1;
GRANT SELECT ON wonderful_distinct_view, wonderful_nullif_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_distinct_view;
SELECT * FROM wonderful_nullif_view;
RESET SESSION AUTHORIZATION;

--
-- A prefix operator of evil's that returns a set, in wonderful's view.
--
SET SESSION AUTHORIZATION regress_evil;
CREATE OPERATOR ### (rightarg = int4, function = evil_srf);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_setop_view AS SELECT ### a AS s FROM t;
GRANT SELECT ON wonderful_setop_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_setop_view;
RESET SESSION AUTHORIZATION;

--
-- JSON_VALUE in wonderful's view, returning evil's type, calls the type's
-- input function.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_json_view AS
	SELECT JSON_VALUE(to_jsonb(a::text), '$' RETURNING evil_int) IS NULL AS n
	FROM t;
GRANT SELECT ON wonderful_json_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_json_view;
RESET SESSION AUTHORIZATION;

--
-- A PASSING clause in wonderful's views, for JSON_VALUE and for JSON_TABLE,
-- gives the path a value of evil's type.  The type is in the string category,
-- so the value is converted with the type's output function.
--
CREATE TYPE evil_string;
CREATE FUNCTION evil_string_in(cstring) RETURNS evil_string
	AS 'int4in' LANGUAGE internal STRICT IMMUTABLE;
CREATE FUNCTION evil_string_out(evil_string) RETURNS cstring
	AS 'test_provenance', 'prov_int4_out' LANGUAGE C STRICT IMMUTABLE;
CREATE TYPE evil_string (input = evil_string_in, output = evil_string_out,
						 like = int4, category = 'S');
ALTER TYPE evil_string OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE TABLE wonderful_strings (s evil_string);
INSERT INTO wonderful_strings VALUES ('7');
CREATE VIEW wonderful_passing_view AS
	SELECT JSON_VALUE(jsonb '1', '$x' PASSING s AS x) AS v
	FROM wonderful_strings;
CREATE VIEW wonderful_passing_table_view AS
	SELECT j.v FROM wonderful_strings,
		JSON_TABLE(jsonb '1', '$' PASSING s AS x
				   COLUMNS (v text PATH '$x')) AS j;
GRANT SELECT ON wonderful_passing_view, wonderful_passing_table_view
	TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_passing_view;
SELECT * FROM wonderful_passing_table_view;
RESET SESSION AUTHORIZATION;

--
-- A row comparison in wonderful's view, answered from an index whose operator
-- class has evil's comparison function.  The executor takes the function from
-- the operator family on account of the operator in the view.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE TABLE wonderful_rows (a int4, b int4);
INSERT INTO wonderful_rows VALUES (1, 2), (7, 8);
CREATE INDEX wonderful_rows_idx
	ON wonderful_rows (a prov_cmp_ops, b prov_cmp_ops);
CREATE VIEW wonderful_rows_view AS
	SELECT a FROM wonderful_rows WHERE (a, b) < (5, 5);
GRANT SELECT ON wonderful_rows_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SET enable_seqscan = off;
SET enable_bitmapscan = off;
SELECT * FROM wonderful_rows_view;
RESET enable_seqscan;
RESET enable_bitmapscan;
RESET SESSION AUTHORIZATION;

--
-- More commands that read a CHECK constraint or an index definition back
-- from the catalogs, run by the superuser on fantastic's tables: making a
-- constraint enforced, REINDEX CONCURRENTLY, and LIKE.  Then a constraint
-- that the planner reads, to see whether it rules the table out, for a query
-- on wonderful's view.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_checked (a int4,
	CONSTRAINT fantastic_checked_later CHECK (evil_f(a) > 0) NOT ENFORCED,
	CONSTRAINT fantastic_checked_folded CHECK (a > evil_immutable(0)));
INSERT INTO fantastic_checked VALUES (5);
CREATE INDEX fantastic_checked_idx ON fantastic_checked ((evil_immutable(a)))
	WHERE evil_immutable(a) > 0;
GRANT SELECT ON fantastic_checked TO PUBLIC;
RESET SESSION AUTHORIZATION;
ALTER TABLE fantastic_checked
	ALTER CONSTRAINT fantastic_checked_later ENFORCED;
REINDEX INDEX CONCURRENTLY fantastic_checked_idx;
CREATE TABLE prov_checked_like (LIKE fantastic_checked INCLUDING CONSTRAINTS);
INSERT INTO prov_checked_like VALUES (6);
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_checked_view AS
	SELECT a FROM fantastic_checked WHERE a > 3;
GRANT SELECT ON wonderful_checked_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SET constraint_exclusion = on;
SELECT * FROM wonderful_checked_view;
RESET constraint_exclusion;
RESET SESSION AUTHORIZATION;

--
-- ALTER DOMAIN ... VALIDATE CONSTRAINT, run by the superuser on fantastic's
-- domain.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE DOMAIN fantastic_late_domain AS int4;
CREATE TABLE fantastic_late (a fantastic_late_domain);
INSERT INTO fantastic_late VALUES (5);
ALTER DOMAIN fantastic_late_domain
	ADD CONSTRAINT fantastic_late_check CHECK (evil_f(VALUE) > 0) NOT VALID;
RESET SESSION AUTHORIZATION;
ALTER DOMAIN fantastic_late_domain VALIDATE CONSTRAINT fantastic_late_check;

--
-- DETACH PARTITION, run by the superuser on a table of fantastic's that a
-- foreign key references, looks for rows that would be left without a match.
-- The key's type is evil's, so the query that looks compares with evil's
-- operator.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_referenced (v evil_int PRIMARY KEY)
	PARTITION BY LIST (v);
CREATE TABLE fantastic_referenced1 PARTITION OF fantastic_referenced
	FOR VALUES IN ('1');
CREATE TABLE fantastic_referenced2 PARTITION OF fantastic_referenced
	FOR VALUES IN ('2');
CREATE TABLE fantastic_referencing (v evil_int REFERENCES fantastic_referenced);
INSERT INTO fantastic_referenced VALUES ('1'), ('2');
INSERT INTO fantastic_referencing VALUES ('1');
RESET SESSION AUTHORIZATION;
ALTER TABLE fantastic_referenced DETACH PARTITION fantastic_referenced2;

--
-- The planner applies the operator in wonderful's view to a statistics
-- object's list of common values, for a plain comparison and for one with an
-- array.  The estimator for the array form is called for each element.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_mcv (a int4, b int4);
INSERT INTO fantastic_mcv SELECT g % 3, g % 3 FROM generate_series(1, 30) g;
CREATE STATISTICS fantastic_mcv_stat (mcv) ON a, b FROM fantastic_mcv;
ANALYZE fantastic_mcv;
GRANT SELECT ON fantastic_mcv TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_mcv_view AS
	SELECT a FROM fantastic_mcv WHERE a =?= 1 AND b =?= 1;
CREATE VIEW wonderful_mcv_any_view AS
	SELECT a FROM fantastic_mcv
	WHERE a =?= ANY (ARRAY[1, 2]) AND b =?= ANY (ARRAY[1, 2]);
GRANT SELECT ON wonderful_mcv_view, wonderful_mcv_any_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
EXPLAIN (COSTS OFF) SELECT * FROM wonderful_mcv_view;
EXPLAIN (COSTS OFF) SELECT * FROM wonderful_mcv_any_view;
RESET SESSION AUTHORIZATION;

--
-- NOT applied to a comparison with an array becomes a comparison using the
-- operator's negator.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_not_any_view AS
	SELECT a FROM t WHERE NOT (a =?= ANY (ARRAY[b, b]));
GRANT SELECT ON wonderful_not_any_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_not_any_view;
RESET SESSION AUTHORIZATION;

--
-- EXISTS in a select list can be answered from a hash table, and then the
-- comparison is commuted to put the outer query's value on the left.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_exists_view AS
	SELECT EXISTS (SELECT 1 FROM alice_values y WHERE y.v = x.v) AS e
	FROM alice_values x LIMIT 1;
GRANT SELECT ON wonderful_exists_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_exists_view;
RESET SESSION AUTHORIZATION;

--
-- To cost a merge join, the planner compares the ends of the two inputs'
-- histograms, with operators it takes from the operator family on account of
-- the join's operator.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE TABLE wonderful_merge (v evil_int);
INSERT INTO wonderful_merge SELECT g::text::evil_int FROM generate_series(1, 30) g;
ANALYZE wonderful_merge;
CREATE VIEW wonderful_merge_view AS
	SELECT x.v FROM wonderful_merge x JOIN wonderful_merge y ON x.v = y.v;
GRANT SELECT ON wonderful_merge_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SET enable_hashjoin = off;
SET enable_nestloop = off;
EXPLAIN (COSTS OFF) SELECT * FROM wonderful_merge_view;
RESET enable_hashjoin;
RESET enable_nestloop;
RESET SESSION AUTHORIZATION;

--
-- A view WITH CHECK OPTION checks each new row against the view's condition.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE TABLE wonderful_checkopt (a int4);
CREATE VIEW wonderful_checkopt_view AS
	SELECT a FROM wonderful_checkopt WHERE evil_f(a) > 0 WITH CHECK OPTION;
GRANT INSERT ON wonderful_checkopt_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO wonderful_checkopt_view VALUES (5);
RESET SESSION AUTHORIZATION;

--
-- Some more forms that an expression in wonderful's view can take: an
-- aggregate's FILTER, a function in ROWS FROM, a function applied to each
-- row with LATERAL, and JSON_TABLE with a column of evil's domain.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_filter_view AS
	SELECT count(*) FILTER (WHERE evil_f(a) > 0) AS c FROM t;
CREATE VIEW wonderful_rows_from_view AS
	SELECT * FROM ROWS FROM (evil_srf(1), generate_series(1, 1)) AS r (x, y);
CREATE VIEW wonderful_lateral_view AS
	SELECT s FROM t, LATERAL evil_srf(t.a) AS s;
CREATE VIEW wonderful_json_table_view AS
	SELECT j.d FROM t, JSON_TABLE(to_jsonb(t.a), '$'
								  COLUMNS (d evil_domain PATH '$')) AS j;
GRANT SELECT ON wonderful_filter_view, wonderful_rows_from_view,
	wonderful_lateral_view, wonderful_json_table_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_filter_view;
SELECT * FROM wonderful_rows_from_view;
SELECT * FROM wonderful_lateral_view;
SELECT * FROM wonderful_json_table_view;
RESET SESSION AUTHORIZATION;

--
-- ALTER COLUMN ... SET EXPRESSION, run by the superuser on fantastic's table,
-- computes the generated column again for the rows the table has.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_regenerated (a int4,
	b int4 GENERATED ALWAYS AS (a + 1) STORED);
INSERT INTO fantastic_regenerated VALUES (1);
RESET SESSION AUTHORIZATION;
ALTER TABLE fantastic_regenerated
	ALTER COLUMN b SET EXPRESSION AS (evil_immutable(a));

--
-- A cursor declared WITH HOLD is run to completion when its transaction
-- commits.
--
SET SESSION AUTHORIZATION regress_alice;
BEGIN;
DECLARE alice_held CURSOR WITH HOLD FOR SELECT a FROM wonderful_view;
COMMIT;
FETCH alice_held;
CLOSE alice_held;
RESET SESSION AUTHORIZATION;

--
-- A parallel worker runs its part of a plan with the chain that the leader
-- has: for a query on wonderful's view, and for a query that a function of
-- wonderful's runs.
--
CREATE FUNCTION evil_parallel(int4) RETURNS int4
	AS 'test_provenance', 'prov_int4' LANGUAGE C STRICT PARALLEL SAFE;
ALTER FUNCTION evil_parallel(int4) OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_parallel_view AS SELECT evil_parallel(a) AS a FROM t;
CREATE FUNCTION wonderful_parallel() RETURNS SETOF int4 LANGUAGE plpgsql
	AS 'BEGIN RETURN QUERY SELECT evil_parallel(a) FROM t; END';
GRANT SELECT ON wonderful_parallel_view TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SET debug_parallel_query = on;
EXPLAIN (COSTS OFF) SELECT * FROM wonderful_parallel_view;
\set SHOW_CONTEXT always
SELECT * FROM wonderful_parallel_view;
SELECT wonderful_parallel();
\set SHOW_CONTEXT errors
RESET debug_parallel_query;
RESET SESSION AUTHORIZATION;

--
-- REFRESH MATERIALIZED VIEW CONCURRENTLY, run by the superuser on fantastic's
-- materialized view, compares the old rows with the new ones using the
-- equality operator of the view's unique index.  The column's type is evil's.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_concurrent_source (v evil_int);
INSERT INTO fantastic_concurrent_source VALUES ('1'), ('2');
CREATE MATERIALIZED VIEW fantastic_concurrent AS
	SELECT v FROM fantastic_concurrent_source;
CREATE UNIQUE INDEX fantastic_concurrent_idx ON fantastic_concurrent (v);
RESET SESSION AUTHORIZATION;
REFRESH MATERIALIZED VIEW CONCURRENTLY fantastic_concurrent;

--
-- Things that are kept for the session have to say what led to each use of
-- them, not what led to the first.  alice reaches evil's tables first
-- through wonderful's views and then through fantastic's; after that the
-- superuser reaches them with no view at all.  Nothing in a later chain
-- should mention an earlier way in.
--
-- The first table has a default, a CHECK constraint, a column of a domain
-- with a constraint, an index on an expression and a foreign key.  Deleting
-- from the table it references runs a query that the foreign key keeps.
-- The second table is partitioned on an expression.
--
SET SESSION AUTHORIZATION regress_evil;
CREATE DOMAIN evil_kept_domain AS int4 CHECK (evil_eq(VALUE, VALUE));
CREATE TABLE evil_kept_pk (k evil_int PRIMARY KEY);
CREATE TABLE evil_kept (a int4 DEFAULT evil_pl(1, 1) CHECK (evil_f(a) > 0),
						d evil_kept_domain,
						k evil_int REFERENCES evil_kept_pk);
CREATE INDEX evil_kept_idx ON evil_kept (evil_immutable(a));
CREATE TABLE evil_kept_parted (a int4) PARTITION BY LIST (evil_immutable(a));
CREATE TABLE evil_kept_part PARTITION OF evil_kept_parted DEFAULT;
CREATE FUNCTION evil_kept_plpgsql() RETURNS int4 LANGUAGE plpgsql
	AS 'DECLARE r int4; BEGIN SELECT evil_f(a) INTO r FROM t; RETURN r; END';
GRANT ALL ON evil_kept_pk, evil_kept, evil_kept_parted TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_kept AS SELECT d, k FROM evil_kept;
CREATE VIEW wonderful_kept_pk AS SELECT k FROM evil_kept_pk;
CREATE VIEW wonderful_kept_parted AS SELECT a FROM evil_kept_parted;
CREATE VIEW wonderful_kept_call AS SELECT evil_kept_plpgsql() AS r;
GRANT ALL ON wonderful_kept, wonderful_kept_pk, wonderful_kept_parted,
	wonderful_kept_call TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE VIEW fantastic_kept AS SELECT d, k FROM evil_kept;
CREATE VIEW fantastic_kept_pk AS SELECT k FROM evil_kept_pk;
CREATE VIEW fantastic_kept_parted AS SELECT a FROM evil_kept_parted;
CREATE VIEW fantastic_kept_call AS SELECT evil_kept_plpgsql() AS r;
GRANT ALL ON fantastic_kept, fantastic_kept_pk, fantastic_kept_parted,
	fantastic_kept_call TO PUBLIC;
RESET SESSION AUTHORIZATION;
INSERT INTO evil_kept_pk VALUES ('1'), ('2'), ('3'), ('4');

SET SESSION AUTHORIZATION regress_alice;
INSERT INTO wonderful_kept VALUES (1, '1');
INSERT INTO fantastic_kept VALUES (1, '1');
RESET SESSION AUTHORIZATION;
INSERT INTO evil_kept (d, k) VALUES (1, '1');

SET SESSION AUTHORIZATION regress_alice;
DELETE FROM wonderful_kept_pk WHERE k = '2';
DELETE FROM fantastic_kept_pk WHERE k = '3';
RESET SESSION AUTHORIZATION;
DELETE FROM evil_kept_pk WHERE k = '4';

SET SESSION AUTHORIZATION regress_alice;
INSERT INTO wonderful_kept_parted VALUES (1);
INSERT INTO fantastic_kept_parted VALUES (1);
RESET SESSION AUTHORIZATION;
INSERT INTO evil_kept_parted VALUES (1);

SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_kept_call;
SELECT * FROM fantastic_kept_call;
RESET SESSION AUTHORIZATION;
SELECT evil_kept_plpgsql();

--
-- More error messages that quote a row or a key, each for a statement that
-- reaches fantastic's table through wonderful's view: a NOT NULL
-- constraint, a row that no partition accepts, a row that the partition
-- named does not accept, a view's WITH CHECK OPTION, a referenced row that
-- is deleted, and a unique constraint checked at the end of the statement.
-- Building a unique index over rows that are already there quotes a key as
-- well.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_quoted (v evil_int, n int4 NOT NULL);
CREATE TABLE fantastic_quoted_parted (v evil_int, n int4)
	PARTITION BY LIST (v);
CREATE TABLE fantastic_quoted_part PARTITION OF fantastic_quoted_parted
	FOR VALUES IN ('1');
CREATE TABLE fantastic_quoted_pk (v evil_int PRIMARY KEY);
CREATE TABLE fantastic_quoted_fk (v evil_int REFERENCES fantastic_quoted_pk);
CREATE TABLE fantastic_quoted_late
	(v evil_int UNIQUE DEFERRABLE INITIALLY DEFERRED);
CREATE TABLE fantastic_quoted_twice (v evil_int);
GRANT ALL ON fantastic_quoted, fantastic_quoted_parted,
	fantastic_quoted_part, fantastic_quoted_pk, fantastic_quoted_fk,
	fantastic_quoted_late, fantastic_quoted_twice TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_quoted AS SELECT * FROM fantastic_quoted;
CREATE VIEW wonderful_quoted_parted AS SELECT * FROM fantastic_quoted_parted;
CREATE VIEW wonderful_quoted_part AS SELECT * FROM fantastic_quoted_part;
CREATE VIEW wonderful_quoted_option AS
	SELECT * FROM fantastic_quoted WHERE n > 0 WITH CHECK OPTION;
CREATE VIEW wonderful_quoted_pk AS SELECT * FROM fantastic_quoted_pk;
CREATE VIEW wonderful_quoted_late AS SELECT * FROM fantastic_quoted_late;
GRANT ALL ON wonderful_quoted, wonderful_quoted_parted, wonderful_quoted_part,
	wonderful_quoted_option, wonderful_quoted_pk, wonderful_quoted_late
	TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET client_min_messages = warning;
INSERT INTO fantastic_quoted_pk VALUES ('1');
INSERT INTO fantastic_quoted_fk VALUES ('1');
INSERT INTO fantastic_quoted_late VALUES ('1');
INSERT INTO fantastic_quoted_twice VALUES ('1'), ('1');
RESET client_min_messages;

SET SESSION AUTHORIZATION regress_alice;
INSERT INTO wonderful_quoted VALUES ('5', NULL);
INSERT INTO wonderful_quoted_parted VALUES ('5', 2);
INSERT INTO wonderful_quoted_part VALUES ('5', 2);
INSERT INTO wonderful_quoted_option VALUES ('5', 0);
DELETE FROM wonderful_quoted_pk;
INSERT INTO wonderful_quoted_late VALUES ('1');
RESET SESSION AUTHORIZATION;
CREATE UNIQUE INDEX ON fantastic_quoted_twice (v);

--
-- More kinds of query in wonderful's views, over a table of fantastic's
-- with a column of evil's type: DISTINCT ON, GROUPING SETS, ORDER BY ...
-- USING, a recursive query that removes duplicates, one that looks for
-- cycles, ordered-set and hypothetical-set aggregates, a window whose
-- partitions and peers are told apart by evil's operators, and a
-- multirange.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_values (v evil_int, n int4);
GRANT SELECT ON fantastic_values TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET client_min_messages = warning;
INSERT INTO fantastic_values VALUES ('1', 1), ('1', 2), ('2', 3);
RESET client_min_messages;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_distinct_on AS
	SELECT DISTINCT ON (v) v, n FROM fantastic_values ORDER BY v, n;
CREATE VIEW wonderful_grouping_sets AS
	SELECT v, n, count(*) FROM fantastic_values
	GROUP BY GROUPING SETS ((v), (n));
CREATE VIEW wonderful_order_using AS
	SELECT v FROM fantastic_values ORDER BY v USING >;
CREATE VIEW wonderful_recursive AS
	WITH RECURSIVE r(v) AS (SELECT v FROM fantastic_values
							UNION SELECT v FROM r)
	SELECT count(*) FROM r;
CREATE VIEW wonderful_cycle AS
	WITH RECURSIVE r(v, n) AS (SELECT v, n FROM fantastic_values WHERE n = 1
							   UNION ALL
							   SELECT v, n + 1 FROM r WHERE n < 2)
		CYCLE v SET is_cycle USING path
	SELECT count(*) FROM r;
CREATE VIEW wonderful_ordered_set AS
	SELECT percentile_disc(0.5) WITHIN GROUP (ORDER BY v) AS p,
		mode() WITHIN GROUP (ORDER BY v) AS m,
		rank('2') WITHIN GROUP (ORDER BY v) AS r
	FROM fantastic_values;
CREATE VIEW wonderful_window AS
	SELECT rank() OVER (PARTITION BY v ORDER BY v) FROM fantastic_values;
CREATE VIEW wonderful_multirange AS
	SELECT evil_int_multirange(evil_int_range(v, v, '[]')) @> v AS c
	FROM fantastic_values WHERE n = 1;
GRANT SELECT ON wonderful_distinct_on, wonderful_grouping_sets,
	wonderful_order_using, wonderful_recursive, wonderful_cycle,
	wonderful_ordered_set, wonderful_window, wonderful_multirange
	TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT n FROM wonderful_distinct_on;
SELECT n, count FROM wonderful_grouping_sets ORDER BY 1, 2;
SELECT count(*) FROM wonderful_order_using;
SELECT * FROM wonderful_recursive;
SELECT * FROM wonderful_cycle;
SELECT r FROM wonderful_ordered_set;
SELECT * FROM wonderful_window;
SELECT * FROM wonderful_multirange;
RESET SESSION AUTHORIZATION;

--
-- Changing a column's type writes out the definitions of the indexes,
-- constraints and statistics objects that use the column, to make them
-- again afterwards.  A constant of evil's type in one of fantastic's
-- definitions is converted to text on account of that definition, though it
-- is the superuser who changes the type.  The same goes for a constant in a
-- partition key expression when an error message shows the key.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_deparsed (a int2, v evil_int,
	CONSTRAINT fantastic_deparsed_check
		CHECK (a > 0 AND v <> '7'::evil_int));
CREATE INDEX fantastic_deparsed_idx ON fantastic_deparsed (a)
	WHERE v < '5'::evil_int;
CREATE STATISTICS fantastic_deparsed_stats
	ON a, (v = '3'::evil_int) FROM fantastic_deparsed;
CREATE TABLE fantastic_deparsed_key (v evil_int)
	PARTITION BY LIST ((evil_int_cmp(v, '2'::evil_int)));
GRANT ALL ON fantastic_deparsed_key TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_deparsed_key AS SELECT * FROM fantastic_deparsed_key;
GRANT ALL ON wonderful_deparsed_key TO PUBLIC;
RESET SESSION AUTHORIZATION;

ALTER TABLE fantastic_deparsed ALTER COLUMN a TYPE int4;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO wonderful_deparsed_key VALUES ('1');
RESET SESSION AUTHORIZATION;

--
-- The message for a duplicate key writes out the index's key columns.  A
-- constant in a key expression is converted to text on account of the index.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_unique_key (v evil_int);
CREATE UNIQUE INDEX fantastic_unique_key_idx
	ON fantastic_unique_key ((evil_int_cmp(v, '2'::evil_int)));
GRANT ALL ON fantastic_unique_key TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_unique_key AS SELECT * FROM fantastic_unique_key;
GRANT ALL ON wonderful_unique_key TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
INSERT INTO wonderful_unique_key VALUES ('1');
INSERT INTO wonderful_unique_key VALUES ('1');
RESET SESSION AUTHORIZATION;

--
-- When an aggregate is computed in two steps, here once per partition and
-- then over the partitions, the second step calls the aggregate's combine
-- function.  Like the transition function, it is there because of the
-- aggregate.
--
CREATE FUNCTION evil_transition(int4, int4) RETURNS int4
	AS 'test_provenance', 'prov_int4_pl' LANGUAGE C STRICT;
CREATE FUNCTION evil_combine(int4, int4) RETURNS int4
	AS 'test_provenance', 'prov_int4_pl' LANGUAGE C STRICT;
ALTER FUNCTION evil_transition(int4, int4) OWNER TO regress_evil;
ALTER FUNCTION evil_combine(int4, int4) OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE AGGREGATE wonderful_two_step_sum(int4) (sfunc = evil_transition,
	stype = int4, combinefunc = evil_combine, initcond = '0');
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_two_step (a int4, b int4) PARTITION BY LIST (b);
CREATE TABLE fantastic_two_step1 PARTITION OF fantastic_two_step
	FOR VALUES IN (1);
CREATE TABLE fantastic_two_step2 PARTITION OF fantastic_two_step
	FOR VALUES IN (2);
INSERT INTO fantastic_two_step VALUES (1, 1), (2, 1), (3, 2), (4, 2);
CREATE VIEW fantastic_two_step_view AS
	SELECT wonderful_two_step_sum(a) FROM fantastic_two_step;
GRANT SELECT ON fantastic_two_step, fantastic_two_step_view TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SET enable_partitionwise_aggregate = on;
EXPLAIN (COSTS OFF) SELECT wonderful_two_step_sum(a) FROM fantastic_two_step;
SELECT wonderful_two_step_sum(a) FROM fantastic_two_step;
SELECT * FROM fantastic_two_step_view;
RESET enable_partitionwise_aggregate;
RESET SESSION AUTHORIZATION;

--
-- Attaching a partition makes the parent's indexes on the new partition and
-- compares the two tables' CHECK constraints as text.  A constant call in
-- fantastic's index predicate is evaluated, and a constant of evil's type in
-- fantastic's constraints written out, on account of the predicate and the
-- constraints, not as though the superuser who attaches the partition had
-- written them.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_attached (a int4, v evil_int,
	CONSTRAINT fantastic_attached_check CHECK (v <> '7'::evil_int))
	PARTITION BY LIST (a);
CREATE INDEX fantastic_attached_idx ON fantastic_attached (a)
	WHERE a < evil_immutable(5);
CREATE TABLE fantastic_attached1 (a int4, v evil_int,
	CONSTRAINT fantastic_attached_check CHECK (v <> '7'::evil_int));
RESET SESSION AUTHORIZATION;

ALTER TABLE fantastic_attached ATTACH PARTITION fantastic_attached1
	FOR VALUES IN (1);

--
-- A value stored into a column is coerced to the column's type, which the
-- table's owner chose.  The cast function and the domain's constraint run
-- on account of the table, whichever statement stores the value, and not
-- as if alice had written the casts herself, as she does at the end.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TYPE fantastic_pair AS (n evil_num, d evil_null_domain);
CREATE TABLE fantastic_stored (a int4 PRIMARY KEY, n evil_num,
	d evil_null_domain, ns evil_num[], p fantastic_pair);
GRANT ALL ON fantastic_stored TO PUBLIC;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_stored (a, n, d) VALUES (1, 5, 6);
INSERT INTO fantastic_stored (a, n, d) SELECT 2, 5, 6;
UPDATE fantastic_stored SET n = 7, d = 8 WHERE a = 1;
UPDATE fantastic_stored SET ns[1] = 9 WHERE a = 1;
UPDATE fantastic_stored SET p.n = 10, p.d = 11 WHERE a = 1;
INSERT INTO fantastic_stored (a, n) VALUES (1, 5)
	ON CONFLICT (a) DO UPDATE SET n = 12;
MERGE INTO fantastic_stored t USING (SELECT 1 AS a) s ON t.a = s.a
	WHEN MATCHED THEN UPDATE SET n = 13, d = 14;
INSERT INTO fantastic_stored (a, n, d)
	VALUES (3, 5::evil_num, 6::evil_null_domain);
RESET SESSION AUTHORIZATION;

--
-- Partitions of partitions, each level with a different owner.  Whether a
-- row is routed to the leaf or the planner adds the leaf to the query, what
-- the leaf's constraint and the middle table's partition key do is there
-- because of each table above them.  The last INSERT finds no partition in
-- the middle table.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_routed (a int4, b int4) PARTITION BY LIST (a);
CREATE TABLE fantastic_routed_middle PARTITION OF fantastic_routed
	FOR VALUES IN (1, 2) PARTITION BY LIST (evil_immutable(b));
CREATE TABLE fantastic_routed_leaf PARTITION OF fantastic_routed_middle
	FOR VALUES IN (1);
ALTER TABLE fantastic_routed_leaf ADD CHECK (evil_f(a) > 0);
GRANT ALL ON fantastic_routed TO PUBLIC;
RESET SESSION AUTHORIZATION;
ALTER TABLE fantastic_routed_middle OWNER TO regress_wonderful;
ALTER TABLE fantastic_routed_leaf OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_routed VALUES (1, 1);
UPDATE fantastic_routed SET a = 2;
SELECT count(*) FROM fantastic_routed WHERE b = 1;
INSERT INTO fantastic_routed VALUES (1, 3);
RESET SESSION AUTHORIZATION;

--
-- A partition has a copy of each CHECK constraint, index and row trigger of
-- its parent, and the copy belongs to the partition's owner.  It is there
-- because of the parent's, and that one because of its parent's, whether
-- alice names the partition or the table at the top.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_copied (a int4, b int4,
	CONSTRAINT fantastic_copied_check CHECK (evil_f(a) > 0))
	PARTITION BY LIST (b);
CREATE TABLE wonderful_copy PARTITION OF fantastic_copied
	FOR VALUES IN (1, 2) PARTITION BY LIST (b);
CREATE TABLE evil_copy PARTITION OF wonderful_copy FOR VALUES IN (1);
CREATE INDEX fantastic_copied_idx ON fantastic_copied ((evil_immutable(a)))
	WHERE evil_immutable(b) > 0;
CREATE TRIGGER fantastic_copied_trigger BEFORE INSERT ON fantastic_copied
	FOR EACH ROW EXECUTE FUNCTION evil_trigger();
GRANT ALL ON fantastic_copied, evil_copy TO PUBLIC;
RESET SESSION AUTHORIZATION;
ALTER TABLE wonderful_copy OWNER TO regress_wonderful;
ALTER TABLE evil_copy OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO evil_copy VALUES (1, 1);
INSERT INTO fantastic_copied VALUES (2, 1);
RESET SESSION AUTHORIZATION;

--
-- A language names its validator and its inline handler, and a type names its
-- type modifier input function, so a call to any of them has the language or
-- the type in its chain.  CREATE CONVERSION calls the function it is given,
-- to see whether it accepts the two encodings.
--
CREATE FUNCTION evil_validator(oid) RETURNS void
	AS 'test_provenance', 'prov_void' LANGUAGE C;
CREATE FUNCTION evil_inline(internal) RETURNS void
	AS 'test_provenance', 'prov_void' LANGUAGE C;
CREATE FUNCTION evil_typmodin(cstring[]) RETURNS int4
	AS 'test_provenance', 'prov_zero' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_conversion(int4, int4, cstring, internal, int4, bool)
	RETURNS int4 AS 'test_provenance', 'prov_zero' LANGUAGE C STRICT;
ALTER FUNCTION evil_validator(oid) OWNER TO regress_evil;
ALTER FUNCTION evil_inline(internal) OWNER TO regress_evil;
ALTER FUNCTION evil_typmodin(cstring[]) OWNER TO regress_evil;
ALTER FUNCTION evil_conversion(int4, int4, cstring, internal, int4, bool)
	OWNER TO regress_evil;
CREATE TRUSTED LANGUAGE wonderful_language HANDLER plpgsql_call_handler
	INLINE evil_inline VALIDATOR evil_validator;
ALTER LANGUAGE wonderful_language OWNER TO regress_wonderful;
CREATE TYPE evil_modified;
CREATE FUNCTION evil_modified_in(cstring) RETURNS evil_modified
	AS 'int4in' LANGUAGE internal STRICT IMMUTABLE;
CREATE FUNCTION evil_modified_out(evil_modified) RETURNS cstring
	AS 'int4out' LANGUAGE internal STRICT IMMUTABLE;
CREATE TYPE evil_modified (input = evil_modified_in,
						   output = evil_modified_out,
						   typmod_in = evil_typmodin, like = int4);
ALTER TYPE evil_modified OWNER TO regress_evil;

SET SESSION AUTHORIZATION regress_alice;
CREATE FUNCTION alice_validated() RETURNS int4 LANGUAGE wonderful_language
	AS 'BEGIN RETURN 1; END';
DO LANGUAGE wonderful_language 'ignored';
SELECT NULL::evil_modified(3);
CREATE TABLE alice_modified (m evil_modified(3));
CREATE CONVERSION alice_conversion FOR 'LATIN1' TO 'UTF8'
	FROM evil_conversion;
RESET SESSION AUTHORIZATION;

--
-- A foreign-data wrapper names its validator and its connection function.
-- CREATE FOREIGN DATA WRAPPER calls the validator the statement gives it; after
-- that the wrapper is in the chain, and for the connection function so is the
-- server, and the subscription when it is what named the server.
--
CREATE FUNCTION evil_options(text[], oid) RETURNS void
	AS 'test_provenance', 'prov_void' LANGUAGE C;
CREATE FUNCTION evil_connection(oid, oid, internal) RETURNS text
	AS 'test_provenance', 'prov_conninfo' LANGUAGE C;
ALTER FUNCTION evil_options(text[], oid) OWNER TO regress_evil;
ALTER FUNCTION evil_connection(oid, oid, internal) OWNER TO regress_evil;
CREATE FOREIGN DATA WRAPPER prov_wrapper VALIDATOR evil_options
	CONNECTION evil_connection OPTIONS (a 'b');
ALTER FOREIGN DATA WRAPPER prov_wrapper OPTIONS (ADD c 'd');
GRANT USAGE ON FOREIGN DATA WRAPPER prov_wrapper TO regress_fantastic;
GRANT pg_create_subscription TO regress_fantastic;
GRANT CREATE ON DATABASE :DBNAME TO regress_fantastic;

SET SESSION AUTHORIZATION regress_fantastic;
CREATE SERVER fantastic_server FOREIGN DATA WRAPPER prov_wrapper
	OPTIONS (a 'b');
ALTER SERVER fantastic_server OPTIONS (ADD c 'd');
CREATE USER MAPPING FOR CURRENT_USER SERVER fantastic_server
	OPTIONS (a 'b');
ALTER USER MAPPING FOR CURRENT_USER SERVER fantastic_server
	OPTIONS (ADD c 'd');
CREATE FOREIGN TABLE fantastic_foreign (a int4) SERVER fantastic_server
	OPTIONS (a 'b');
ALTER FOREIGN TABLE fantastic_foreign OPTIONS (ADD c 'd');
ALTER FOREIGN TABLE fantastic_foreign ALTER a OPTIONS (ADD e 'f');
CREATE SUBSCRIPTION fantastic_subscription SERVER fantastic_server
	PUBLICATION nothing WITH (connect = false, slot_name = NONE);
ALTER SUBSCRIPTION fantastic_subscription SERVER fantastic_server;
-- To drop a subscription that has a slot, the connection string is built for
-- the subscription, whose row is gone by then, so it cannot be named.  The
-- connection then fails.
ALTER SUBSCRIPTION fantastic_subscription SET (slot_name = 'fantastic_slot');
DROP SUBSCRIPTION fantastic_subscription;
ALTER SUBSCRIPTION fantastic_subscription SET (slot_name = NONE);
DROP SUBSCRIPTION fantastic_subscription;
RESET SESSION AUTHORIZATION;
REVOKE CREATE ON DATABASE :DBNAME FROM regress_fantastic;
REVOKE pg_create_subscription FROM regress_fantastic;

--
-- More conversions through I/O functions.  The table whose column supplies
-- the value is named for an array's elements too, and comes after the table
-- whose column the value is assigned to.  Once the conversion is stored in a
-- view, the rule is the reason for the call, and the table is not named.
-- A result column that is a view's column names the view.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_source (v evil_int, a evil_int[]);
INSERT INTO fantastic_source VALUES ('5', '{6}');
GRANT SELECT ON fantastic_source TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE TABLE wonderful_texts (t text);
GRANT ALL ON wonderful_texts TO PUBLIC;
CREATE VIEW wonderful_converted AS SELECT v::text FROM fantastic_source;
GRANT SELECT ON wonderful_converted TO PUBLIC;
CREATE VIEW wonderful_passed AS SELECT v FROM fantastic_source;
GRANT SELECT ON wonderful_passed TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT v::text FROM fantastic_source;
SELECT a::text[] FROM fantastic_source;
INSERT INTO wonderful_texts SELECT v FROM fantastic_source;
SELECT * FROM wonderful_converted;
SELECT v FROM wonderful_passed;
RESET SESSION AUTHORIZATION;

--
-- A type modifier is also looked up when a column definition is merged with
-- an inherited one, when a column changes type, when a type name is read
-- from a string, and when PL/pgSQL declares a variable.  A function that
-- reads a type name from a string is itself in the chain.
--
SET SESSION AUTHORIZATION regress_alice;
CREATE TABLE alice_modified_child (m evil_modified(3))
	INHERITS (alice_modified);
ALTER TABLE alice_modified_child ADD COLUMN n evil_modified(3);
ALTER TABLE alice_modified ADD COLUMN n evil_modified(3);
ALTER TABLE alice_modified ALTER COLUMN m TYPE evil_modified(4);
SELECT 'evil_modified(3)'::regtype;
SELECT to_regtype('evil_modified(3)');
SELECT to_regtypemod('evil_modified(3)');
SELECT to_regprocedure('abs(evil_modified(3))');
DO $$ DECLARE x evil_modified(3); BEGIN NULL; END $$;
CREATE FUNCTION alice_declares() RETURNS void LANGUAGE plpgsql
	AS $$ DECLARE x evil_modified(3); BEGIN NULL; END $$;
-- make the next call compile the function again
ALTER FUNCTION alice_declares() COST 10;
SELECT alice_declares();
RESET SESSION AUTHORIZATION;

--
-- A constant part of a partition's index expression or predicate is
-- evaluated when the tree is first loaded, and for the same reasons as the
-- rest of it is evaluated later.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_part_folded (a int4, b int4) PARTITION BY LIST (b);
CREATE INDEX fantastic_part_folded_idx
	ON fantastic_part_folded ((a + evil_immutable(1)))
	WHERE b > evil_immutable(2);
CREATE TABLE fantastic_part_folded1 PARTITION OF fantastic_part_folded DEFAULT;
GRANT ALL ON fantastic_part_folded TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_part_folded VALUES (1, 1);
RESET SESSION AUTHORIZATION;

--
-- An operator that the executor, or a function, finds in an operator class
-- on account of something in the query has that in its chain: the equality
-- operator for an aggregate's DISTINCT, the one array_position() looks up,
-- and the one mode() uses.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_distinct_aggregate AS
	SELECT count(DISTINCT v) AS one, count(DISTINCT (v, v)) AS two
	FROM alice_values;
GRANT SELECT ON wonderful_distinct_aggregate TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_distinct_aggregate;
SELECT array_position(array_agg(v), '5') IS NOT NULL AS found
	FROM alice_values;
SELECT mode() WITHIN GROUP (ORDER BY v) IS NOT NULL AS found
	FROM alice_values;
RESET SESSION AUTHORIZATION;


--
-- ANALYZE calls a type's analyze function because of the column it is
-- gathering statistics for.  For a type that can be compared for equality
-- but not sorted, it counts distinct values with the equality operator.  The
-- same goes for an expression in a statistics object.
--
CREATE TYPE evil_analyzed;
CREATE FUNCTION evil_analyzed_in(cstring) RETURNS evil_analyzed
	AS 'int4in' LANGUAGE internal STRICT IMMUTABLE;
CREATE FUNCTION evil_analyzed_out(evil_analyzed) RETURNS cstring
	AS 'int4out' LANGUAGE internal STRICT IMMUTABLE;
CREATE FUNCTION evil_analyze(internal) RETURNS bool
	AS 'test_provenance', 'prov_zero' LANGUAGE C STRICT;
ALTER FUNCTION evil_analyze(internal) OWNER TO regress_evil;
CREATE TYPE evil_analyzed (input = evil_analyzed_in,
						   output = evil_analyzed_out, like = int4,
						   analyze = evil_analyze);
ALTER TYPE evil_analyzed OWNER TO regress_evil;
CREATE TYPE evil_unsorted;
CREATE FUNCTION evil_unsorted_in(cstring) RETURNS evil_unsorted
	AS 'int4in' LANGUAGE internal STRICT IMMUTABLE;
CREATE FUNCTION evil_unsorted_out(evil_unsorted) RETURNS cstring
	AS 'int4out' LANGUAGE internal STRICT IMMUTABLE;
CREATE TYPE evil_unsorted (input = evil_unsorted_in,
						   output = evil_unsorted_out, like = int4);
ALTER TYPE evil_unsorted OWNER TO regress_evil;
CREATE FUNCTION evil_unsorted_eq(evil_unsorted, evil_unsorted) RETURNS bool
	AS 'test_provenance', 'prov_int4_eq' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_unsorted_hash(evil_unsorted) RETURNS int4
	AS 'hashint4' LANGUAGE internal STRICT IMMUTABLE;
ALTER FUNCTION evil_unsorted_eq(evil_unsorted, evil_unsorted)
	OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_evil;
CREATE OPERATOR = (leftarg = evil_unsorted, rightarg = evil_unsorted,
				   function = evil_unsorted_eq, commutator = =, hashes);
RESET SESSION AUTHORIZATION;
CREATE OPERATOR CLASS evil_unsorted_ops DEFAULT FOR TYPE evil_unsorted
	USING hash AS OPERATOR 1 =, FUNCTION 1 evil_unsorted_hash(evil_unsorted);
SET SESSION AUTHORIZATION regress_alice;
CREATE TABLE alice_analyzed (a evil_analyzed, u evil_unsorted);
INSERT INTO alice_analyzed VALUES ('1', '1'), ('2', '2'), ('3', '2');
ANALYZE alice_analyzed;
CREATE STATISTICS alice_analyzed_stat ON (COALESCE(u, u))
	FROM alice_analyzed;
ANALYZE alice_analyzed (u);
RESET SESSION AUTHORIZATION;

--
-- CREATE and ALTER TEXT SEARCH DICTIONARY call the template's init function
-- to check the options, because of the statement.
--
CREATE FUNCTION evil_dict_init(internal) RETURNS internal
	AS 'test_provenance', 'prov_zero' LANGUAGE C;
ALTER FUNCTION evil_dict_init(internal) OWNER TO regress_evil;
CREATE TEXT SEARCH TEMPLATE evil_template
	(INIT = evil_dict_init, LEXIZE = dsimple_lexize);
SET SESSION AUTHORIZATION regress_alice;
CREATE TEXT SEARCH DICTIONARY alice_dictionary
	(TEMPLATE = evil_template, accept = 1);
ALTER TEXT SEARCH DICTIONARY alice_dictionary (accept = 2);
DROP TEXT SEARCH DICTIONARY alice_dictionary;
RESET SESSION AUTHORIZATION;

--
-- A partition key expression with a part that can be computed in advance.
-- That is done when the key is first asked for by something that can say
-- why: here the command that creates a partition, then alice's INSERT, then
-- the planner for her query.  Granting a privilege makes the key be loaded
-- again.
--
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_keyfold (a int4)
	PARTITION BY RANGE ((a + evil_immutable(3)));
CREATE TABLE fantastic_keyfold1 PARTITION OF fantastic_keyfold
	FOR VALUES FROM (0) TO (100);
GRANT ALL ON fantastic_keyfold TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_keyfold VALUES (1);
RESET SESSION AUTHORIZATION;
GRANT SELECT ON fantastic_keyfold TO regress_wonderful;
SET SESSION AUTHORIZATION regress_alice;
SELECT count(*) FROM fantastic_keyfold;
RESET SESSION AUTHORIZATION;
-- Commands that load the key for some other purpose compute nothing.  The
-- next query does.
SET SESSION AUTHORIZATION regress_fantastic;
CREATE INDEX ON fantastic_keyfold (a);
ALTER TABLE fantastic_keyfold ADD COLUMN b int4;
ALTER TABLE fantastic_keyfold DROP COLUMN b;
CREATE TRIGGER fantastic_keyfold_trigger BEFORE UPDATE ON fantastic_keyfold
	FOR EACH ROW EXECUTE FUNCTION suppress_redundant_updates_trigger();
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT count(*) FROM fantastic_keyfold;
RESET SESSION AUTHORIZATION;
-- A partition's constraint needs the key of each ancestor, because of the
-- bound of the partition below it.
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_keyfold2 PARTITION OF fantastic_keyfold
	FOR VALUES FROM (100) TO (200)
	PARTITION BY LIST ((a + evil_immutable(4)));
CREATE TABLE fantastic_keyfold2a PARTITION OF fantastic_keyfold2
	FOR VALUES IN (104);
GRANT ALL ON fantastic_keyfold2a TO PUBLIC;
RESET SESSION AUTHORIZATION;
GRANT SELECT ON fantastic_keyfold, fantastic_keyfold2 TO regress_wonderful;
SET SESSION AUTHORIZATION regress_alice;
INSERT INTO fantastic_keyfold2a VALUES (100);
RESET SESSION AUTHORIZATION;
REVOKE SELECT ON fantastic_keyfold, fantastic_keyfold2, fantastic_keyfold2a
	FROM regress_wonderful;
SET SESSION AUTHORIZATION regress_alice;
SELECT pg_get_partition_constraintdef('fantastic_keyfold2a'::regclass);
RESET SESSION AUTHORIZATION;

--
-- format_type calls a type modifier output function for the type.
--
CREATE FUNCTION evil_typmodout(int4) RETURNS cstring
	AS 'test_provenance', 'prov_int4_out' LANGUAGE C STRICT IMMUTABLE;
ALTER FUNCTION evil_typmodout(int4) OWNER TO regress_evil;
CREATE TYPE evil_printed;
CREATE FUNCTION evil_printed_in(cstring) RETURNS evil_printed
	AS 'int4in' LANGUAGE internal STRICT IMMUTABLE;
CREATE FUNCTION evil_printed_out(evil_printed) RETURNS cstring
	AS 'int4out' LANGUAGE internal STRICT IMMUTABLE;
CREATE TYPE evil_printed (input = evil_printed_in,
						  output = evil_printed_out,
						  typmod_in = evil_typmodin,
						  typmod_out = evil_typmodout, like = int4);
ALTER TYPE evil_printed OWNER TO regress_evil;
SET SESSION AUTHORIZATION regress_alice;
SELECT format_type('evil_printed'::regtype, 7);
RESET SESSION AUTHORIZATION;

--
-- ALTER TABLE ... ADD FOREIGN KEY checks the existing rows one at a time when
-- the user may not read the referenced table.  Each check looks the row up
-- in the referenced table's index, and compares with an operator taken from
-- the index's operator family.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE TABLE wonderful_unreadable_pk (v evil_int PRIMARY KEY);
INSERT INTO wonderful_unreadable_pk VALUES ('1');
GRANT REFERENCES ON wonderful_unreadable_pk TO regress_fantastic;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_rowwise_fk (v evil_int);
INSERT INTO fantastic_rowwise_fk VALUES ('1');
ALTER TABLE fantastic_rowwise_fk
	ADD FOREIGN KEY (v) REFERENCES wonderful_unreadable_pk;
RESET SESSION AUTHORIZATION;


--
-- A type modifier in a function's body is read when the text that holds it
-- is parsed: for an SQL function when it is created, when the planner inlines
-- it and when it is first run, and for a PL/pgSQL expression when it is first
-- evaluated.  wonderful's functions are run by alice.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE FUNCTION wonderful_sql_modified() RETURNS bool LANGUAGE sql
	AS $$ SELECT NULL::evil_modified(3) IS NULL $$;
CREATE FUNCTION wonderful_sql_modified_rows() RETURNS SETOF bool
	LANGUAGE sql STABLE
	AS $$ SELECT NULL::evil_modified(3) IS NULL $$;
CREATE FUNCTION wonderful_sql_modified_run() RETURNS bool LANGUAGE sql
	SET enable_sort = on
	AS $$ SELECT NULL::evil_modified(3) IS NULL $$;
CREATE FUNCTION wonderful_plpgsql_modified() RETURNS bool LANGUAGE plpgsql
	AS $$ BEGIN RETURN NULL::evil_modified(3) IS NULL; END $$;
SET SESSION AUTHORIZATION regress_alice;
SELECT wonderful_sql_modified();
SELECT * FROM wonderful_sql_modified_rows();
SELECT wonderful_sql_modified_run();
SELECT wonderful_plpgsql_modified();
RESET SESSION AUTHORIZATION;


--
-- An extension's script is read from a file on the server, so what it runs
-- has a chain that ends there, whoever asked for the extension.  This one
-- calls evil's function, and it is trusted, so alice can create it too.
--
CREATE EXTENSION test_provenance_script;
DROP EXTENSION test_provenance_script;
GRANT CREATE ON DATABASE :DBNAME TO regress_alice;
SET SESSION AUTHORIZATION regress_alice;
CREATE EXTENSION test_provenance_script;
RESET SESSION AUTHORIZATION;
DROP EXTENSION test_provenance_script;
REVOKE CREATE ON DATABASE :DBNAME FROM regress_alice;


--
-- IMPORT FOREIGN SCHEMA runs commands that the wrapper hands back.  They are
-- there because of the foreign server, which is there because of the
-- statement.  Here alice imports from fantastic's server, and the command
-- has options for evil's validator to look at.
--
CREATE FUNCTION prov_import_handler() RETURNS fdw_handler
	AS 'test_provenance' LANGUAGE C;
CREATE FOREIGN DATA WRAPPER prov_importing_wrapper
	HANDLER prov_import_handler VALIDATOR evil_options;
GRANT USAGE ON FOREIGN DATA WRAPPER prov_importing_wrapper
	TO regress_fantastic;
SET SESSION AUTHORIZATION regress_fantastic;
CREATE SERVER fantastic_import_server
	FOREIGN DATA WRAPPER prov_importing_wrapper;
GRANT USAGE ON FOREIGN SERVER fantastic_import_server TO regress_alice;
SET SESSION AUTHORIZATION regress_alice;
IMPORT FOREIGN SCHEMA alice_imported FROM SERVER fantastic_import_server
	INTO prov;
RESET SESSION AUTHORIZATION;


--
-- A support function that replaces a call in FROM with a query of its own
-- making, here one that calls evil_f.  The call is there because of the
-- support function, which is there because of wonderful's function.
--
CREATE FUNCTION inline_support(internal) RETURNS internal
	AS 'test_provenance', 'prov_inline_support' LANGUAGE C STRICT;
CREATE FUNCTION wonderful_from(int4) RETURNS SETOF int4
	LANGUAGE plpgsql STABLE AS 'BEGIN RETURN NEXT $1; END';
ALTER FUNCTION wonderful_from(int4) OWNER TO regress_wonderful;
ALTER FUNCTION wonderful_from(int4) SUPPORT inline_support;
SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_from(5);
RESET SESSION AUTHORIZATION;

--
-- ALTER TYPE changing the type of an attribute that the constraint of evil's
-- domain mentions.  The constraint is dropped and added again, and that is
-- why its expression is simplified.  Only the superuser can do this when the
-- domain is not the type owner's.
--
SET SESSION AUTHORIZATION regress_wonderful;
CREATE TYPE wonderful_pair AS (a int4, b int4);
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_evil;
CREATE DOMAIN evil_pair AS wonderful_pair
	CHECK ((VALUE).a > evil_immutable(0));
RESET SESSION AUTHORIZATION;
ALTER TYPE wonderful_pair ALTER ATTRIBUTE a TYPE int8;

--
-- A foreign table that reads a file calls the input function of each
-- column's type.  fantastic's table has a column of evil's type.  alice reads
-- it through wonderful's view, and then the superuser analyzes it.
--
CREATE EXTENSION file_fdw;
CREATE SERVER prov_files FOREIGN DATA WRAPPER file_fdw;
\getenv abs_srcdir PG_ABS_SRCDIR
\set filename :abs_srcdir '/data/evil_ints.data'
CREATE FOREIGN TABLE fantastic_file (v evil_int) SERVER prov_files
	OPTIONS (filename :'filename');
ALTER FOREIGN TABLE fantastic_file OWNER TO regress_fantastic;
SET SESSION AUTHORIZATION regress_fantastic;
GRANT SELECT ON fantastic_file TO regress_wonderful;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_file_view AS SELECT v FROM fantastic_file;
GRANT SELECT ON wonderful_file_view TO regress_alice;
RESET SESSION AUTHORIZATION;
SET SESSION AUTHORIZATION regress_alice;
SELECT count(v) FROM wonderful_file_view;
RESET SESSION AUTHORIZATION;
ANALYZE fantastic_file;

--
-- A system provenance that some extension has registered is written out by
-- name, since its number means nothing in another backend.
--
CREATE FUNCTION registered_round_trip(text) RETURNS text
	AS 'test_provenance', 'prov_registered_round_trip' LANGUAGE C STRICT;
SELECT registered_round_trip('test provenance');
SELECT registered_round_trip('9 lives (and "more")');
SELECT registered_round_trip('');

--
-- An entry of every built-in kind can be described, here for an object that
-- does not exist.
--
CREATE FUNCTION describe_kinds() RETURNS text
	AS 'test_provenance', 'prov_describe_kinds' LANGUAGE C STRICT;
SELECT describe_kinds();

DROP SCHEMA prov CASCADE;
DROP EXTENSION plsample;
DROP ROLE regress_alice, regress_wonderful, regress_fantastic, regress_evil,
	regress_bob, regress_carol;
