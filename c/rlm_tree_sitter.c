#include "rlm_tree_sitter_internal.h"

PL_blob_t language_blob;
PL_blob_t parser_blob;
PL_blob_t tree_blob;
PL_blob_t node_blob;
PL_blob_t query_blob;
PL_blob_t query_cursor_blob;

functor_t functor_error2;
functor_t functor_tree_sitter_error2;
functor_t functor_point2;
functor_t functor_query_compile2;
functor_t functor_query_match3;
functor_t functor_query_capture2;
functor_t functor_query_predicate_step2;

static functor_t functor_changed_range4;
static functor_t functor_list_cell2;

#define RLM_TS_REPARSE_CHUNK_BYTES 4096

typedef struct rlm_ts_reparse_input {
    const char *source;
    uint32_t length;
    bool interrupted;
} rlm_ts_reparse_input;

static const char *read_reparse_input(void *payload,
                                      uint32_t byte_index,
                                      TSPoint position,
                                      uint32_t *bytes_read)
{
    rlm_ts_reparse_input *input = payload;
    uint32_t remaining;

    (void)position;
    if (PL_handle_signals() < 0) {
        input->interrupted = true;
        *bytes_read = 0;
        return NULL;
    }
    if (byte_index >= input->length) {
        *bytes_read = 0;
        return NULL;
    }
    remaining = input->length - byte_index;
    *bytes_read = remaining < RLM_TS_REPARSE_CHUNK_BYTES
                    ? remaining
                    : RLM_TS_REPARSE_CHUNK_BYTES;
    return input->source + byte_index;
}

static int get_edit_uint32(term_t term, uint32_t *value)
{
    int64_t integer;

    if (!PL_get_int64_ex(term, &integer)) {
        return FALSE;
    }
    if (integer < 0 || integer > (int64_t)UINT32_MAX) {
        return PL_domain_error("tree_sitter_edit_uint32", term);
    }
    *value = (uint32_t)integer;
    return TRUE;
}

static int load_edit_point(term_t row_term,
                           term_t column_term,
                           TSPoint *point)
{
    uint32_t row;
    uint32_t column;

    if (!get_edit_uint32(row_term, &row)) {
        return FALSE;
    }
    if (!get_edit_uint32(column_term, &column)) {
        return FALSE;
    }
    point->row = row;
    point->column = column;
    return TRUE;
}

foreign_t pl_ts_tree_edit(term_t tree_term,
                          term_t start_byte_term,
                          term_t old_end_byte_term,
                          term_t new_end_byte_term,
                          term_t start_row_term,
                          term_t start_column_term,
                          term_t old_end_row_term,
                          term_t old_end_column_term,
                          term_t new_end_row_term,
                          term_t new_end_column_term)
{
    rlm_ts_tree_resource *tree;
    TSInputEdit edit;

    if (!get_tree(tree_term, &tree) || !require_open_tree(tree)) {
        return FALSE;
    }
    if (!get_edit_uint32(start_byte_term, &edit.start_byte) ||
        !get_edit_uint32(old_end_byte_term, &edit.old_end_byte) ||
        !get_edit_uint32(new_end_byte_term, &edit.new_end_byte) ||
        !load_edit_point(start_row_term, start_column_term, &edit.start_point) ||
        !load_edit_point(old_end_row_term,
                         old_end_column_term,
                         &edit.old_end_point) ||
        !load_edit_point(new_end_row_term,
                         new_end_column_term,
                         &edit.new_end_point)) {
        return FALSE;
    }
    if (edit.start_byte > edit.old_end_byte ||
        edit.start_byte > edit.new_end_byte ||
        edit.start_point.row > edit.old_end_point.row ||
        (edit.start_point.row == edit.old_end_point.row &&
         edit.start_point.column > edit.old_end_point.column) ||
        edit.start_point.row > edit.new_end_point.row ||
        (edit.start_point.row == edit.new_end_point.row &&
         edit.start_point.column > edit.new_end_point.column)) {
        return PL_domain_error("tree_sitter_input_edit", tree_term);
    }

    pthread_mutex_lock(&tree->lock);
    if (!tree->open || !tree->tree) {
        pthread_mutex_unlock(&tree->lock);
        return raise_tree_sitter_error("closed_tree",
                                       "tree handle is closed");
    }
    ts_tree_edit(tree->tree, &edit);
    pthread_mutex_unlock(&tree->lock);
    return TRUE;
}

foreign_t pl_ts_reparse(term_t parser_term,
                        term_t old_tree_term,
                        term_t source_term,
                        term_t new_tree_term)
{
    rlm_ts_parser_resource *parser;
    rlm_ts_tree_resource *old_tree_resource;
    rlm_ts_tree_resource *resource;
    char *source = NULL;
    size_t source_length = 0;
    rlm_ts_reparse_input string_input;
    TSInput input;
    TSTree *old_tree = NULL;
    TSTree *tree;
    const TSLanguage *parser_language = NULL;
    const TSLanguage *old_tree_language = NULL;

    if (!get_parser(parser_term, &parser) || !require_open_parser(parser)) {
        return FALSE;
    }
    if (!parser->language) {
        return raise_tree_sitter_error("parser_without_language",
                                       "parser has no language configured");
    }
    if (!get_tree(old_tree_term, &old_tree_resource) ||
        !require_open_tree(old_tree_resource)) {
        return FALSE;
    }

    pthread_mutex_lock(&parser->language->lock);
    if (parser->language->library && parser->language->language) {
        parser_language = parser->language->language;
    }
    pthread_mutex_unlock(&parser->language->lock);
    if (!parser_language) {
        return raise_tree_sitter_error("language_lifetime",
                                       "parser language is no longer available");
    }

    pthread_mutex_lock(&old_tree_resource->lock);
    if (old_tree_resource->open && old_tree_resource->tree &&
        old_tree_resource->language) {
        old_tree = old_tree_resource->tree;
        pthread_mutex_lock(&old_tree_resource->language->lock);
        if (old_tree_resource->language->library &&
            old_tree_resource->language->language) {
            old_tree_language = old_tree_resource->language->language;
        }
        pthread_mutex_unlock(&old_tree_resource->language->lock);
    }
    pthread_mutex_unlock(&old_tree_resource->lock);
    if (!old_tree || !old_tree_language) {
        return raise_tree_sitter_error("closed_tree",
                                       "tree handle is closed");
    }
    if (parser_language != old_tree_language) {
        return raise_tree_sitter_error(
            "language_mismatch",
            "parser language differs from the old tree grammar");
    }

    if (!get_utf8_text(source_term, &source, &source_length)) {
        return FALSE;
    }
    if (source_length > UINT32_MAX) {
        PL_free(source);
        return PL_representation_error("tree_sitter_source_length");
    }

    string_input.source = source;
    string_input.length = (uint32_t)source_length;
    string_input.interrupted = false;
    input.payload = &string_input;
    input.read = read_reparse_input;
    input.encoding = TSInputEncodingUTF8;
    input.decode = NULL;
    tree = ts_parser_parse(parser->parser, old_tree, input);
    PL_free(source);
    if (string_input.interrupted) {
        if (tree) {
            ts_tree_delete(tree);
        }
        return FALSE;
    }
    if (!tree) {
        return raise_tree_sitter_error("parse_failed",
                                       "Tree-sitter returned NULL while reparsing source");
    }

    resource = calloc(1, sizeof(*resource));
    if (!resource) {
        ts_tree_delete(tree);
        return PL_resource_error("memory");
    }
    if (pthread_mutex_init(&resource->lock, NULL) != 0) {
        ts_tree_delete(tree);
        free(resource);
        return PL_resource_error("memory");
    }
    if (!language_retain(parser->language, false, NULL)) {
        ts_tree_delete(tree);
        pthread_mutex_destroy(&resource->lock);
        free(resource);
        return raise_tree_sitter_error(
            "language_lifetime",
            "parser language could not be retained for tree lifetime");
    }
    resource->tree = tree;
    resource->language = parser->language;
    resource->owner_thread = parser->owner_thread;
    resource->blob_alive = true;
    resource->open = true;
    if (!PL_is_variable(new_tree_term)) {
        ts_tree_delete(tree);
        language_release(parser->language);
        pthread_mutex_destroy(&resource->lock);
        free(resource);
        return FALSE;
    }
    {
        rlm_ts_tree_resource *pointer = resource;
        atom_t tree_atom = PL_new_blob(&pointer, sizeof(pointer), &tree_blob);

        if (!tree_atom) {
            ts_tree_delete(tree);
            language_release(parser->language);
            pthread_mutex_destroy(&resource->lock);
            free(resource);
            return PL_resource_error("memory");
        }
        if (!PL_unify_atom(new_tree_term, tree_atom)) {
            /* The blob atom now owns the resource until atom GC invokes
               release_tree_blob; freeing it here would double-free. */
            PL_unregister_atom(tree_atom);
            return FALSE;
        }
        PL_unregister_atom(tree_atom);
    }
    return TRUE;
}

static int unify_changed_range(term_t term, const TSRange *range)
{
    term_t args = PL_new_term_refs(4);
    term_t value = PL_new_term_ref();

    if (!args || !value) {
        return PL_resource_error("memory");
    }
    if (!PL_put_integer(args + 0, (long)range->start_byte) ||
        !PL_put_integer(args + 1, (long)range->end_byte) ||
        !unify_point(args + 2, range->start_point) ||
        !unify_point(args + 3, range->end_point) ||
        !PL_cons_functor_v(value, functor_changed_range4, args)) {
        return FALSE;
    }
    return PL_unify(term, value);
}

foreign_t pl_ts_tree_changed_ranges(term_t old_tree_term,
                                    term_t new_tree_term,
                                    term_t ranges_term)
{
    rlm_ts_tree_resource *old_resource;
    rlm_ts_tree_resource *new_resource;
    TSTree *old_tree = NULL;
    TSTree *new_tree = NULL;
    TSRange *ranges = NULL;
    uint32_t length = 0;
    uint32_t index;
    term_t list = PL_new_term_ref();
    term_t head = PL_new_term_ref();
    term_t cell = PL_new_term_ref();
    term_t cell_args = PL_new_term_refs(2);

    if (!list || !head || !cell || !cell_args) {
        return PL_resource_error("memory");
    }
    if (!get_tree(old_tree_term, &old_resource) ||
        !require_open_tree(old_resource)) {
        return FALSE;
    }
    if (!get_tree(new_tree_term, &new_resource) ||
        !require_open_tree(new_resource)) {
        return FALSE;
    }

    pthread_mutex_lock(&old_resource->lock);
    if (old_resource->open && old_resource->tree) {
        old_tree = old_resource->tree;
    }
    pthread_mutex_unlock(&old_resource->lock);
    pthread_mutex_lock(&new_resource->lock);
    if (new_resource->open && new_resource->tree) {
        new_tree = new_resource->tree;
    }
    pthread_mutex_unlock(&new_resource->lock);
    if (!old_tree || !new_tree) {
        return raise_tree_sitter_error("closed_tree",
                                       "tree handle is closed");
    }

    ranges = ts_tree_get_changed_ranges(old_tree, new_tree, &length);
    if (!PL_put_nil(list)) {
        if (ranges) {
            free(ranges);
        }
        return FALSE;
    }
    if (length > 0 && !ranges) {
        return raise_tree_sitter_error(
            "changed_ranges",
            "Tree-sitter returned no range array for a non-zero length");
    }
    for (index = length; index-- > 0;) {
        if (!PL_put_variable(head) ||
            !PL_put_variable(cell) ||
            !PL_put_variable(cell_args + 0) ||
            !PL_put_variable(cell_args + 1) ||
            !unify_changed_range(head, &ranges[index]) ||
            !PL_put_term(cell_args + 0, head) ||
            !PL_put_term(cell_args + 1, list) ||
            !PL_cons_functor_v(cell, functor_list_cell2, cell_args) ||
            !PL_put_term(list, cell)) {
            if (ranges) {
                free(ranges);
            }
            return FALSE;
        }
    }
    if (ranges) {
        free(ranges);
    }
    return PL_unify(ranges_term, list);
}

install_t install(void)
{
    language_blob.magic = PL_BLOB_MAGIC;
    language_blob.flags = 0;
    language_blob.name = "rlm_tree_sitter_language";
    language_blob.release = release_language_blob;

    parser_blob.magic = PL_BLOB_MAGIC;
    parser_blob.flags = 0;
    parser_blob.name = "rlm_tree_sitter_parser";
    parser_blob.release = release_parser_blob;

    tree_blob.magic = PL_BLOB_MAGIC;
    tree_blob.flags = 0;
    tree_blob.name = "rlm_tree_sitter_tree";
    tree_blob.release = release_tree_blob;

    node_blob.magic = PL_BLOB_MAGIC;
    node_blob.flags = 0;
    node_blob.name = "rlm_tree_sitter_node";
    node_blob.release = release_node_blob;

    query_blob.magic = PL_BLOB_MAGIC;
    query_blob.flags = 0;
    query_blob.name = "rlm_tree_sitter_query";
    query_blob.release = release_query_blob;

    query_cursor_blob.magic = PL_BLOB_MAGIC;
    query_cursor_blob.flags = 0;
    query_cursor_blob.name = "rlm_tree_sitter_query_cursor";
    query_cursor_blob.release = release_query_cursor_blob;

    PL_register_blob_type(&language_blob);
    PL_register_blob_type(&parser_blob);
    PL_register_blob_type(&tree_blob);
    PL_register_blob_type(&node_blob);
    PL_register_blob_type(&query_blob);
    PL_register_blob_type(&query_cursor_blob);

    functor_error2 = PL_new_functor(PL_new_atom("error"), 2);
    functor_tree_sitter_error2 = PL_new_functor(PL_new_atom("tree_sitter_error"), 2);
    functor_point2 = PL_new_functor(PL_new_atom("point"), 2);
    functor_query_compile2 = PL_new_functor(PL_new_atom("query_compile"), 2);
    functor_query_match3 = PL_new_functor(PL_new_atom("ts_match"), 3);
    functor_query_capture2 = PL_new_functor(PL_new_atom("ts_capture"), 2);
    functor_query_predicate_step2 = PL_new_functor(PL_new_atom("predicate_step"), 2);
    functor_changed_range4 = PL_new_functor(PL_new_atom("changed_range"), 4);
    functor_list_cell2 = PL_new_functor(PL_new_atom("[|]"), 2);

    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_runtime_abi", 2,
                                  (pl_function_t)pl_ts_runtime_abi, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_language_load", 3,
                                  (pl_function_t)pl_ts_language_load, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_language_abi", 2,
                                  (pl_function_t)pl_ts_language_abi, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_language_close", 2,
                                  (pl_function_t)pl_ts_language_close, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_parser_create", 1,
                                  (pl_function_t)pl_ts_parser_create, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_parser_set_language", 3,
                                  (pl_function_t)pl_ts_parser_set_language, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_parser_close", 2,
                                  (pl_function_t)pl_ts_parser_close, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_parse_string", 3,
                                  (pl_function_t)pl_ts_parse_string, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_tree_root", 2,
                                  (pl_function_t)pl_ts_tree_root, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_tree_close", 2,
                                  (pl_function_t)pl_ts_tree_close, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_tree_edit", 10,
                                  (pl_function_t)pl_ts_tree_edit, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_reparse", 4,
                                  (pl_function_t)pl_ts_reparse, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_tree_changed_ranges", 3,
                                  (pl_function_t)pl_ts_tree_changed_ranges, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_type", 2,
                                  (pl_function_t)pl_ts_node_type, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_named", 1,
                                  (pl_function_t)pl_ts_node_named, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_has_error", 1,
                                  (pl_function_t)pl_ts_node_has_error, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_is_error", 1,
                                  (pl_function_t)pl_ts_node_is_error, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_is_missing", 1,
                                  (pl_function_t)pl_ts_node_is_missing, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_start_byte", 2,
                                  (pl_function_t)pl_ts_node_start_byte, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_end_byte", 2,
                                  (pl_function_t)pl_ts_node_end_byte, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_start_point", 2,
                                  (pl_function_t)pl_ts_node_start_point, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_end_point", 2,
                                  (pl_function_t)pl_ts_node_end_point, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_child_count", 2,
                                  (pl_function_t)pl_ts_node_child_count, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_named_child_count", 2,
                                  (pl_function_t)pl_ts_node_named_child_count, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_child", 3,
                                  (pl_function_t)pl_ts_node_child, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_child_field_name", 3,
                                  (pl_function_t)pl_ts_node_child_field_name, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_named_child", 3,
                                  (pl_function_t)pl_ts_node_named_child, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_named_child_field_name", 3,
                                  (pl_function_t)pl_ts_node_named_child_field_name, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_field", 3,
                                  (pl_function_t)pl_ts_node_field, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_parent", 2,
                                  (pl_function_t)pl_ts_node_parent, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_node_child_index", 2,
                                  (pl_function_t)pl_ts_node_child_index, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_compile", 3,
                                  (pl_function_t)pl_ts_query_compile, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_close", 2,
                                  (pl_function_t)pl_ts_query_close, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_pattern_count", 2,
                                  (pl_function_t)pl_ts_query_pattern_count, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_capture_count", 2,
                                  (pl_function_t)pl_ts_query_capture_count, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_string_count", 2,
                                  (pl_function_t)pl_ts_query_string_count, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_capture_name", 3,
                                  (pl_function_t)pl_ts_query_capture_name, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_capture_quantifier", 4,
                                  (pl_function_t)pl_ts_query_capture_quantifier, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_string_value", 3,
                                  (pl_function_t)pl_ts_query_string_value, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_predicates", 3,
                                  (pl_function_t)pl_ts_query_predicates, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_cursor_create", 1,
                                  (pl_function_t)pl_ts_query_cursor_create, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_cursor_close", 2,
                                  (pl_function_t)pl_ts_query_cursor_close, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_cursor_exec", 3,
                                  (pl_function_t)pl_ts_query_cursor_exec, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_cursor_set_byte_range", 3,
                                  (pl_function_t)pl_ts_query_cursor_set_byte_range, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_cursor_set_point_range", 3,
                                  (pl_function_t)pl_ts_query_cursor_set_point_range, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_cursor_set_match_limit", 2,
                                  (pl_function_t)pl_ts_query_cursor_set_match_limit, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_cursor_did_exceed_match_limit", 1,
                                  (pl_function_t)pl_ts_query_cursor_did_exceed_match_limit, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_next_match", 2,
                                  (pl_function_t)pl_ts_query_next_match, 0);
    PL_register_foreign_in_module("rlm_tree_sitter", "$ts_query_next_capture", 3,
                                  (pl_function_t)pl_ts_query_next_capture, 0);
}

install_t uninstall(void)
{
    PL_unregister_blob_type(&node_blob);
    PL_unregister_blob_type(&query_cursor_blob);
    PL_unregister_blob_type(&query_blob);
    PL_unregister_blob_type(&tree_blob);
    PL_unregister_blob_type(&parser_blob);
    PL_unregister_blob_type(&language_blob);
}
