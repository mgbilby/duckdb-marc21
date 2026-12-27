CREATE OR REPLACE MACRO marc_type_of_resource(leader) AS
    CASE marc_record_type(leader)
        WHEN 'a' THEN 'text'
        WHEN 't' THEN 'text'
        WHEN 'e' THEN 'cartographic'
        WHEN 'f' THEN 'cartographic'
        WHEN 'c' THEN 'notated music'
        WHEN 'd' THEN 'notated music'
        WHEN 'i' THEN 'sound recording-nonmusical'
        WHEN 'j' THEN 'sound recording-musical'
        WHEN 'k' THEN 'still image'
        WHEN 'g' THEN 'moving image'
        WHEN 'r' THEN 'three dimensional object'
        WHEN 'm' THEN 'software, multimedia'
        WHEN 'p' THEN 'mixed material'
        WHEN 'o' THEN 'kit'
    END;

-- Simple Dublin Core: title 245$a$b, creator 1XX$a, contributor 7XX$a,
-- subject 6XX$a, description 520/500, publisher+date 260/264 (date falls back
-- to 008/07-10), format 300$a, identifier 020/022/856$u, language 008/35-37
-- then 041$a, relation 530/787$t, coverage 651$a, rights 506/540.
CREATE OR REPLACE MACRO marc_dublin_core(leader, fields) AS {
    'title': nullif(marc_trim_punct(concat_ws(' ',
                 marc_subfield(fields, '245', 'a'),
                 marc_subfield(fields, '245', 'b'))), ''),
    'creator': marc_trim_punct(coalesce(marc_subfield(fields, '100', 'a'),
                                        marc_subfield(fields, '110', 'a'),
                                        marc_subfield(fields, '111', 'a'))),
    'subject': list_filter(
        list_transform(
            list_filter(fields, lambda f: f.tag LIKE '6%' AND f.subfields IS NOT NULL),
            lambda f: marc_trim_punct(
                list_filter(f.subfields, lambda s: s.code = 'a')[1].value)),
        lambda v: v IS NOT NULL),
    'description': coalesce(marc_subfield(fields, '520', 'a'),
                            marc_subfield(fields, '500', 'a')),
    'publisher': marc_trim_punct(coalesce(marc_subfield(fields, '260', 'b'),
                                          marc_subfield(fields, '264', 'b'))),
    'contributor': list_filter(
        list_transform(
            list_filter(fields, lambda f:
                f.tag IN ('700', '710', '711') AND f.subfields IS NOT NULL),
            lambda f: marc_trim_punct(
                list_filter(f.subfields, lambda s: s.code = 'a')[1].value)),
        lambda v: v IS NOT NULL),
    'date': marc_trim_punct(coalesce(
        marc_subfield(fields, '260', 'c'),
        marc_subfield(fields, '264', 'c'),
        nullif(trim(marc_control_pos(marc_control_field(fields, '008'), 7, 4)), ''))),
    'type': marc_type_of_resource(leader),
    'format': marc_trim_punct(marc_subfield(fields, '300', 'a')),
    'identifier': marc_subfields(fields, '020', 'a')
               || marc_subfields(fields, '022', 'a')
               || marc_subfields(fields, '856', 'u'),
    'language': coalesce(
        nullif(trim(marc_control_pos(marc_control_field(fields, '008'), 35, 3)), ''),
        marc_subfield(fields, '041', 'a')),
    'relation': marc_trim_punct(coalesce(marc_subfield(fields, '530', 'a'),
                                         marc_subfield(fields, '787', 't'))),
    'coverage': marc_trim_punct(marc_subfield(fields, '651', 'a')),
    'rights': coalesce(marc_subfield(fields, '506', 'a'),
                       marc_subfield(fields, '540', 'a'))
};

-- <originInfo> from an instance publication struct (helper for marc_mods_xml).
CREATE OR REPLACE MACRO marc_mods_origininfo(pub) AS
    CASE WHEN pub.place IS NULL AND pub.publisher IS NULL
              AND struct_extract(pub, 'date') IS NULL
         THEN ''
         ELSE concat('<originInfo>',
              CASE WHEN pub.place IS NOT NULL
                   THEN '<place><placeTerm type="text">' || marc_xml_escape(pub.place)
                        || '</placeTerm></place>' ELSE '' END,
              CASE WHEN pub.publisher IS NOT NULL
                   THEN '<publisher>' || marc_xml_escape(pub.publisher) || '</publisher>'
                   ELSE '' END,
              CASE WHEN struct_extract(pub, 'date') IS NOT NULL
                   THEN '<dateIssued>' || marc_xml_escape(struct_extract(pub, 'date'))
                        || '</dateIssued>' ELSE '' END,
              '</originInfo>')
    END;

-- MODS XML string: titleInfo, name, typeOfResource, originInfo, language,
-- physicalDescription, subject, identifier.  Elements are emitted only when
-- their source data exists, so the output stays well-formed and minimal.
CREATE OR REPLACE MACRO marc_mods_xml(leader, fields) AS
    concat(
        '<mods xmlns="http://www.loc.gov/mods/v3">',
        CASE WHEN marc_subfield(fields, '245', 'a') IS NOT NULL
             THEN '<titleInfo><title>' ||
                  marc_xml_escape(marc_trim_punct(concat_ws(' ',
                      marc_subfield(fields, '245', 'a'),
                      marc_subfield(fields, '245', 'b')))) ||
                  '</title></titleInfo>'
             ELSE '' END,
        coalesce(list_aggregate(
            list_transform(
                list_filter(fields, lambda f:
                    f.tag IN ('100', '110', '111', '700', '710', '711')
                    AND f.subfields IS NOT NULL),
                lambda f: '<name><namePart>' ||
                    marc_xml_escape(marc_trim_punct(
                        list_filter(f.subfields, lambda s: s.code = 'a')[1].value)) ||
                    '</namePart></name>'),
            'string_agg', ''), ''),
        CASE WHEN marc_type_of_resource(leader) IS NOT NULL
             THEN '<typeOfResource>' || marc_type_of_resource(leader) || '</typeOfResource>'
             ELSE '' END,
        marc_mods_origininfo(struct_extract(marc_instance(leader, fields), 'publication')),
        CASE WHEN nullif(trim(marc_control_pos(marc_control_field(fields, '008'), 35, 3)), '') IS NOT NULL
             THEN '<language><languageTerm type="code" authority="iso639-2b">' ||
                  trim(marc_control_pos(marc_control_field(fields, '008'), 35, 3)) ||
                  '</languageTerm></language>'
             ELSE '' END,
        CASE WHEN marc_subfield(fields, '300', 'a') IS NOT NULL
             THEN '<physicalDescription><extent>' ||
                  marc_xml_escape(marc_trim_punct(marc_subfield(fields, '300', 'a'))) ||
                  '</extent></physicalDescription>'
             ELSE '' END,
        coalesce(list_aggregate(
            list_transform(
                list_filter(fields, lambda f: f.tag LIKE '6%' AND f.subfields IS NOT NULL),
                lambda f: CASE WHEN len(list_filter(f.subfields, lambda s: s.code = 'a')) > 0
                    THEN '<subject><topic>' ||
                         marc_xml_escape(marc_trim_punct(
                             list_filter(f.subfields, lambda s: s.code = 'a')[1].value)) ||
                         '</topic></subject>' END),
            'string_agg', ''), ''),
        coalesce(list_aggregate(
            list_transform(marc_subfields(fields, '020', 'a'),
                lambda v: '<identifier type="isbn">' || marc_xml_escape(v) || '</identifier>'),
            'string_agg', ''), ''),
        coalesce(list_aggregate(
            list_transform(marc_subfields(fields, '022', 'a'),
                lambda v: '<identifier type="issn">' || marc_xml_escape(v) || '</identifier>'),
            'string_agg', ''), ''),
        '</mods>');

-- ---------------------------------------------------------------------------
-- Linked data: URIs and authority identifiers carried in $0/$1.
-- ---------------------------------------------------------------------------

-- Every $0/$1 value that looks like a URI, with its field tag and code.
