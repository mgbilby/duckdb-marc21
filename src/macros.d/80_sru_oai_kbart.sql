CREATE OR REPLACE MACRO marc_readsru(base, query_, max_records := 50) AS TABLE
SELECT * FROM read_marcxml(
    base || '?version=1.1&operation=searchRetrieve&recordSchema=marcxml' ||
    '&maximumRecords=' || max_records || '&query=' || url_encode(query_));

CREATE OR REPLACE MACRO marc_readoai(base, metadata_prefix := 'marc21', set_ := NULL) AS TABLE
SELECT * FROM read_marcxml(
    base || '?verb=ListRecords&metadataPrefix=' || metadata_prefix ||
    coalesce('&set=' || url_encode(set_), ''));

-- ---------------------------------------------------------------------------
-- KBART holdings files (KBART Phase II / NISO RP-9): tab-separated, one
-- header row, every value textual.  marc_read_kbart passes the file's
-- columns through unchanged (SELECT *, all VARCHAR, original header names)
-- rather than demanding the full standard column list — real vendor files
-- omit and append columns freely, so presence checks belong to the caller.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE MACRO marc_read_kbart(path) AS TABLE
SELECT * FROM read_csv(path,
                       delim := e'\t',
                       header := true,
                       all_varchar := true,
                       normalize_names := false);

-- An 856 40 (HTTP / resource itself) field struct for a KBART title_url,
-- with an optional $z public note.  Compatible with marc_add_field and the
-- nested `fields` layout.
CREATE OR REPLACE MACRO marc_kbart_856(title_url, link_text) AS
    struct_pack(
        tag := '856', ind1 := '4', ind2 := '0', value := NULL::VARCHAR,
        subfields := list_filter([
            struct_pack(code := 'u', value := title_url),
            CASE WHEN link_text IS NOT NULL
                 THEN struct_pack(code := 'z', value := link_text) END
        ], lambda s: s IS NOT NULL));

-- Minimal e-resource record from one KBART row: STRUCT(leader, fields) ready
-- for COPY (FORMAT marc) or further marc_add_field/marc_set_subfield editing.
-- Deliberate simplifications, documented rather than configured:
--   * leader is a fixed monograph-style '00000nam a2200000 a 4500' even for
--     serials (lengths are recomputed by the writer);
--   * online_identifier lands in 022 when it normalizes as an ISSN
--     (marc_issn), else in 020 when it normalizes as an ISBN (marc_isbn13),
--     else nowhere;
--   * 245 00 $a takes publication_title verbatim (no nonfiling calculation),
--     260 $b takes publisher_name, 856 40 $u takes title_url;
--   * absent (NULL) inputs simply drop their field — no 008 or 001 is built,
--     so stamp provenance with marc_add_local/marc_stamp before export.
CREATE OR REPLACE MACRO marc_kbart_to_marc(publication_title, online_identifier,
                                           title_url, publisher_name) AS
    struct_pack(
        leader := '00000nam a2200000 a 4500',
        fields := list_filter([
            CASE WHEN marc_issn(online_identifier) IS NOT NULL THEN
                struct_pack(tag := '022', ind1 := ' ', ind2 := ' ', value := NULL::VARCHAR,
                            subfields := [struct_pack(code := 'a',
                                                      value := marc_issn(online_identifier))]) END,
            CASE WHEN marc_issn(online_identifier) IS NULL
                  AND marc_isbn13(online_identifier) IS NOT NULL THEN
                struct_pack(tag := '020', ind1 := ' ', ind2 := ' ', value := NULL::VARCHAR,
                            subfields := [struct_pack(code := 'a',
                                                      value := marc_isbn13(online_identifier))]) END,
            CASE WHEN publication_title IS NOT NULL THEN
                struct_pack(tag := '245', ind1 := '0', ind2 := '0', value := NULL::VARCHAR,
                            subfields := [struct_pack(code := 'a', value := publication_title)]) END,
            CASE WHEN publisher_name IS NOT NULL THEN
                struct_pack(tag := '260', ind1 := ' ', ind2 := ' ', value := NULL::VARCHAR,
                            subfields := [struct_pack(code := 'b', value := publisher_name)]) END,
            CASE WHEN title_url IS NOT NULL THEN
                marc_kbart_856(title_url, NULL) END
        ], lambda f: f IS NOT NULL));

-- ---------------------------------------------------------------------------
-- Local-field templating: build a data field from parallel code/value lists
-- and insert it in tag order (marc_add_field's default placement).
-- ---------------------------------------------------------------------------
