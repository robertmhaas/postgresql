--
-- Values of evil's type turned into XML in wonderful's view: by an XML
-- expression, and by a function that runs a query.  The type's output
-- function is called on account of the expression in the one case and of
-- the function in the other.
--
-- This is a test of its own because the results depend on whether the
-- server was built with libxml.
--
CREATE ROLE regress_alice;
CREATE ROLE regress_wonderful;
CREATE ROLE regress_fantastic;
CREATE ROLE regress_evil;

CREATE SCHEMA prov;
GRANT ALL ON SCHEMA prov TO PUBLIC;
SET search_path = prov;

CREATE TYPE evil_int;
CREATE FUNCTION evil_int_in(cstring) RETURNS evil_int
	AS 'test_provenance', 'prov_int4_in' LANGUAGE C STRICT IMMUTABLE;
CREATE FUNCTION evil_int_out(evil_int) RETURNS cstring
	AS 'test_provenance', 'prov_int4_out' LANGUAGE C STRICT IMMUTABLE;
CREATE TYPE evil_int (input = evil_int_in, output = evil_int_out,
					  like = int4);
ALTER TYPE evil_int OWNER TO regress_evil;

SET SESSION AUTHORIZATION regress_fantastic;
CREATE TABLE fantastic_values (v evil_int);
GRANT SELECT ON fantastic_values TO PUBLIC;
RESET SESSION AUTHORIZATION;
SET client_min_messages = warning;
INSERT INTO fantastic_values VALUES ('1');
RESET client_min_messages;

SET SESSION AUTHORIZATION regress_wonderful;
CREATE VIEW wonderful_element AS
	SELECT xmlelement(name e, xmlattributes(v AS a), v, ARRAY[v])::text AS x
	FROM fantastic_values;
CREATE VIEW wonderful_forest AS
	SELECT xmlforest(v)::text AS f FROM fantastic_values;
CREATE VIEW wonderful_query_to_xml AS
	SELECT query_to_xml('SELECT v FROM prov.fantastic_values',
						false, true, '')::text AS q;
GRANT SELECT ON wonderful_element TO PUBLIC;
GRANT SELECT ON wonderful_forest TO PUBLIC;
GRANT SELECT ON wonderful_query_to_xml TO PUBLIC;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_alice;
SELECT * FROM wonderful_element;
SELECT * FROM wonderful_forest;
SELECT * FROM wonderful_query_to_xml;
RESET SESSION AUTHORIZATION;

DROP SCHEMA prov CASCADE;
DROP ROLE regress_alice, regress_wonderful, regress_fantastic, regress_evil;
