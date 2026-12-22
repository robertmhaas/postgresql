/* src/test/modules/test_provenance/test_provenance_script--1.0.sql */

-- complain if script is sourced in psql, rather than via CREATE EXTENSION
\echo Use "CREATE EXTENSION test_provenance_script" to load this file. \quit

-- CREATE EXTENSION hides notices, and the test's reports are notices.
SET client_min_messages = notice;

-- Call a function that the test has put where the extension is created.
SELECT prov.evil_f(1);
