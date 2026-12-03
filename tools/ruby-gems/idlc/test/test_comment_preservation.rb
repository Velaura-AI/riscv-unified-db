# Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
# SPDX-License-Identifier: BSD-3-Clause-Clear

# frozen_string_literal: true

require "minitest/autorun"
require "tree_sitter"
require_relative "../lib/idlc/ts_parser"
require_relative "../lib/idlc/ts_ast_builder"
require_relative "../lib/idlc/passes/prune"
require_relative "../lib/idlc/passes/gen_adoc"

class TestCommentPreservation < Minitest::Test
  LABEL = "[TEST]"

  def ts_ast(source, root: :statement_list)
    parser = TreeSitter::Parser.new
    parser.language = Idl::TsParser.language
    tree = parser.parse_string(nil, source)
    ast = Idl::TsAstBuilder.new(source).build(tree.root_node)
    ast.set_input_file(LABEL, 0)
    ast
  end

  # ---------------------------------------------------------------------------
  # attach_comments_to_siblings: end-of-line comment
  # ---------------------------------------------------------------------------

  def test_eol_comment_is_trailing_of_preceding_statement
    src = "x = 1; # eol\ny = 2;"
    body = ts_ast(src)
    stmts = body.stmts
    assert_equal 2, stmts.length
    assert_equal 1, stmts[0].trailing_comments.length, "eol comment should be trailing of x=1"
    assert_equal 0, stmts[1].leading_comments.length, "y=2 should have no leading comments"
    assert_includes stmts[0].trailing_comments[0].to_idl, "eol"
  end

  # ---------------------------------------------------------------------------
  # attach_comments_to_siblings: own-line leading comment (no blank line)
  # ---------------------------------------------------------------------------

  def test_own_line_comment_no_blank_is_leading_of_next
    src = "x = 1;\n# leads y\ny = 2;"
    body = ts_ast(src)
    stmts = body.stmts
    assert_equal 2, stmts.length
    assert_equal 0, stmts[0].trailing_comments.length
    assert_equal 1, stmts[1].leading_comments.length, "comment should be leading of y=2"
    assert_includes stmts[1].leading_comments[0].to_idl, "leads y"
  end

  # ---------------------------------------------------------------------------
  # attach_comments_to_siblings: own-line with blank line is trailing
  # ---------------------------------------------------------------------------

  def test_own_line_comment_with_blank_line_is_trailing_of_prev
    src = "x = 1;\n# trails x\n\ny = 2;"
    body = ts_ast(src)
    stmts = body.stmts
    assert_equal 2, stmts.length
    assert_equal 1, stmts[0].trailing_comments.length, "comment should be trailing of x=1"
    assert_equal 0, stmts[1].leading_comments.length
    assert_includes stmts[0].trailing_comments[0].to_idl, "trails x"
  end

  # ---------------------------------------------------------------------------
  # attach_comments_to_siblings: multi-line trailing block (continuation)
  # ---------------------------------------------------------------------------

  def test_multiline_trailing_block_stays_with_preceding
    src = "x = 1;  # first\n         # second\n         # third\ny = 2;"
    body = ts_ast(src)
    stmts = body.stmts
    assert_equal 2, stmts.length
    assert_equal 3, stmts[0].trailing_comments.length, "all 3 comment lines trail x=1"
    assert_equal 0, stmts[1].leading_comments.length
  end

  # ---------------------------------------------------------------------------
  # to_idl_with_comments round-trip
  # ---------------------------------------------------------------------------

  def test_to_idl_with_comments_emits_leading_comment
    src = "x = 1;\n# leads y\ny = 2;"
    body = ts_ast(src)
    output = body.to_idl(include_comments: true)
    assert_includes output, "# leads y"
    assert_includes output, "y = 2"
  end

  def test_to_idl_without_include_comments_omits_comments
    src = "x = 1;\n# leads y\ny = 2;"
    body = ts_ast(src)
    output = body.to_idl
    refute_includes output, "# leads y"
  end

  # ---------------------------------------------------------------------------
  # Prune: comments in kept branch survive, comments in pruned branch drop
  # ---------------------------------------------------------------------------

  def test_prune_keeps_comments_in_live_branch
    require_relative "../lib/idlc/passes/prune"

    # Build a function body with an if/else where XLEN=64 eliminates the else
    src = <<~IDL
      Bits<32> x;
      Bits<32> y;
      if (XLEN == 64) {
        # keep this
        x = 1;
      } else {
        # drop this
        y = 2;
      }
    IDL

    body = ts_ast(src)
    symtab = Idl::SymbolTable.new
    symtab.add("XLEN", Idl::Var.new("XLEN", Idl::AstNode::Bits64Type, 64))

    pruned = body.prune(symtab)
    output = pruned.to_idl(include_comments: true)

    assert_includes output, "# keep this", "comment from live branch should survive"
    refute_includes output, "# drop this", "comment from dead branch should be absent"
  end

  # ---------------------------------------------------------------------------
  # dup preserves comments (used by prune default path)
  # ---------------------------------------------------------------------------

  def test_dup_copies_comments
    src = "# leading\nx = 1;"
    body = ts_ast(src)
    stmt = body.stmts[0]
    assert_equal 1, stmt.leading_comments.length

    duped = stmt.dup
    assert_equal 1, duped.leading_comments.length
    refute_same stmt.leading_comments, duped.leading_comments, "dup should have independent comment array"
  end

  # ---------------------------------------------------------------------------
  # Comment block opening a body (spec rule 4) and blank lines
  # ---------------------------------------------------------------------------

  def test_header_comment_block_is_attached_whole
    body = ts_ast("# one\n# two\n# three\nx = 1;\ny = 2;")
    assert_equal ["# one", "# two", "# three"], body.stmts[0].leading_comments.map { |c| c.to_idl.chomp }
  end

  def test_header_comment_block_precedes_statement_list_comments
    body = ts_ast("# header\nx = 1;")
    assert_equal ["# header"], body.stmts[0].leading_comments.map { |c| c.to_idl.chomp }
    refute body.stmts[0].blank_line_before, "the first statement of a body never has a blank line before it"
  end

  def test_blank_line_inside_header_block_is_recorded
    body = ts_ast("# one\n\n# two\nx = 1;")
    comments = body.stmts[0].leading_comments
    assert_equal 2, comments.length
    refute comments[0].blank_line_before
    assert comments[1].blank_line_before
  end

  def test_block_opening_comment_with_blank_line_is_leading
    src = "if (a == 1) {\n  # explains the block\n\n  x = 1;\n}"
    if_ast = ts_ast(src).stmts[0]
    assert_equal ["# explains the block"], if_ast.if_body.stmts[0].leading_comments.map { |c| c.to_idl.chomp }
  end

  def test_blank_line_before_statement
    stmts = ts_ast("x = 1;\n\ny = 2;\nz = 3;").stmts
    refute stmts[0].blank_line_before
    assert stmts[1].blank_line_before
    refute stmts[2].blank_line_before
  end

  def test_blank_line_before_statement_with_leading_comment_is_measured_at_the_comment
    stmts = ts_ast("x = 1;\n\n# about y\ny = 2;").stmts
    assert stmts[1].blank_line_before
    stmts = ts_ast("x = 1;\n# about y\ny = 2;").stmts
    refute stmts[1].blank_line_before
  end

  def test_blank_line_before_statement_inside_block
    if_ast = ts_ast("if (a == 1) {\n  x = 1;\n\n  y = 2;\n}").stmts[0]
    assert if_ast.if_body.stmts[1].blank_line_before
  end

  def test_own_line_marks_trailing_comments
    src = "x = 1;  # first\n         # second\ny = 2;"
    trailing = ts_ast(src).stmts[0].trailing_comments
    refute trailing[0].own_line, "eol comment shares the statement's line"
    assert trailing[1].own_line
  end

  def test_copy_trivia_from_copies_blank_line
    stmts = ts_ast("x = 1;\n\n# c\ny = 2;").stmts
    copy = Idl::NoopAst.new.copy_trivia_from(stmts[1])
    assert copy.blank_line_before
    assert_equal ["# c"], copy.leading_comments.map { |c| c.to_idl.chomp }
  end

  # ---------------------------------------------------------------------------
  # Prune carries trivia (spec rules 1-3)
  # ---------------------------------------------------------------------------

  DECLS = "Bits<32> x;\nBits<32> y;\n"

  def pruned(src, xlen: 64)
    body = ts_ast(DECLS + src)
    symtab = Idl::SymbolTable.new
    symtab.add("XLEN", Idl::Var.new("XLEN", Idl::AstNode::Bits64Type, xlen))
    body.prune(symtab)
  end

  def texts(comments) = comments.map { |c| c.to_idl.chomp }

  def test_kept_if_keeps_its_comments
    out = pruned("# pick\nif ($pc == 1) {\n  x = 1;\n}\n")
    if_ast = out.stmts.find { |s| s.is_a?(Idl::IfAst) }
    refute_nil if_ast
    assert_equal ["# pick"], texts(if_ast.leading_comments)
  end

  def test_kept_if_with_promoted_elsif_keeps_its_comments
    out = pruned("# chain\nif ($pc == 1) {\n  x = 1;\n} else if (XLEN == 64) {\n  x = 2;\n} else {\n  x = 3;\n}\n")
    if_ast = out.stmts.find { |s| s.is_a?(Idl::IfAst) }
    refute_nil if_ast
    assert_equal ["# chain"], texts(if_ast.leading_comments)
  end

  def test_spliced_true_branch_takes_the_if_comments
    out = pruned("\n# rv64 only\nif (XLEN == 64) {\n  # inner\n  x = 1;\n}\n")
    body = out.stmts.find { |s| s.is_a?(Idl::IfBodyAst) }
    refute_nil body, "the taken branch should be spliced as an IfBodyAst"
    assert_equal ["# rv64 only"], texts(body.leading_comments)
    assert body.blank_line_before
    assert_equal ["# inner"], texts(body.stmts[0].leading_comments)
  end

  def test_spliced_else_branch_takes_the_if_comments
    out = pruned("# width\nif (XLEN == 32) {\n  x = 1;\n} else {\n  x = 2;\n}\n")
    body = out.stmts.find { |s| s.is_a?(Idl::IfBodyAst) }
    refute_nil body
    assert_equal ["# width"], texts(body.leading_comments)
  end

  def test_nested_splices_keep_outer_then_inner
    out = pruned("# outer\nif (XLEN == 64) {\n  # inner if\n  if (XLEN > 32) {\n    x = 1;\n  }\n}\n")
    outer = out.stmts.find { |s| s.is_a?(Idl::IfBodyAst) }
    inner = outer.stmts.find { |s| s.is_a?(Idl::IfBodyAst) }
    assert_equal ["# outer"], texts(outer.leading_comments)
    assert_equal ["# inner if"], texts(inner.leading_comments)
  end

  def test_removed_if_drops_comments_keeps_blank_line
    out = pruned("x = 1;\n\n# rv32 only\nif (XLEN == 32) {\n  x = 2;\n}\ny = 2;\n")
    noop = out.stmts.find { |s| s.is_a?(Idl::NoopAst) }
    refute_nil noop, "the dead if should prune to a NoopAst"
    assert_empty noop.leading_comments
    assert noop.blank_line_before
  end

  def test_conditional_return_with_true_condition_keeps_trivia
    out = pruned("x = 1;\n\n# rv64 returns early\nreturn 0 if (XLEN == 64);\n")
    ret = out.stmts.last
    refute_kind_of Idl::ConditionalReturnStatementAst, ret, "a decided condition should prune to its return"
    assert_equal ["# rv64 returns early"], texts(ret.leading_comments)
    assert ret.blank_line_before
  end

  def test_statement_rebuild_keeps_blank_line
    out = pruned("x = 1;\n\ny = 2;\n")
    assert out.stmts.last.blank_line_before
  end

  def test_reprune_keeps_spliced_comments
    once = pruned("# rv64 only\nif (XLEN == 64) {\n  x = 1;\n}\n")
    symtab = Idl::SymbolTable.new
    symtab.add("XLEN", Idl::Var.new("XLEN", Idl::AstNode::Bits64Type, 64))
    twice = once.prune(symtab)
    body = twice.stmts.find { |s| s.is_a?(Idl::IfBodyAst) }
    refute_nil body
    assert_equal ["# rv64 only"], texts(body.leading_comments)
  end

  # ---------------------------------------------------------------------------
  # gen_adoc(include_comments: true)
  # ---------------------------------------------------------------------------

  def test_gen_adoc_without_keyword_prints_no_comments
    out = pruned("# c\nx = 1;  # eol\n")
    refute_includes out.gen_adoc, "#"
  end

  def test_gen_adoc_prints_leading_and_eol_comments
    out = pruned("\n# set x\nx = 1;  # eol\ny = 2;\n")
    assert_equal "Bits<32> x;\nBits<32> y;\n\n# set x\nx = 1;  # eol\ny = 2;",
                 out.gen_adoc(include_comments: true)
  end

  def test_gen_adoc_keeps_authored_spacing_after_hash
    out = pruned("#   indented text\n#no space\nx = 1;  #  eol  \n")
    assert_equal "Bits<32> x;\nBits<32> y;\n#   indented text\n#no space\nx = 1;  #  eol", out.gen_adoc(include_comments: true)
  end

  def test_gen_adoc_spliced_branch_layout
    src = "\n# rv64 only\nif (XLEN == 64) {\n  # inner\n  x = 1;\n} else {\n  # dead\n  x = 2;\n}\ny = 3;\n"
    assert_equal "Bits<32> x;\nBits<32> y;\n\n# rv64 only\n# inner\nx = 1;\ny = 3;",
                 pruned(src).gen_adoc(include_comments: true)
  end

  def test_gen_adoc_empty_splice_prints_no_comment
    src = "# nothing left\nif (XLEN == 64) {\n  if (XLEN == 32) {\n    x = 1;\n  }\n}\ny = 3;\n"
    out = pruned(src).gen_adoc(include_comments: true)
    refute_includes out, "nothing left"
    assert_equal "Bits<32> x;\nBits<32> y;\ny = 3;", out
  end

  def test_gen_adoc_removed_if_keeps_paragraph_break
    src = "x = 1;\n\n# rv32 only\nif (XLEN == 32) {\n  x = 2;\n}\ny = 2;\n"
    assert_equal "Bits<32> x;\nBits<32> y;\nx = 1;\n\ny = 2;", pruned(src).gen_adoc(include_comments: true)
  end

  def test_gen_adoc_kept_if_comments_and_nested_indent
    src = "# pick\nif ($pc == 1) {\n  # one\n  x = 1;\n\n  x = 2;\n} else {\n  x = 3;\n}\n"
    assert_equal "Bits<32> x;\nBits<32> y;\n# pick\nif pass:[(]$pc == 1) {\n  # one\n  x = 1;\n\n  x = 2;\n} else {\n  x = 3;\n}",
                 pruned(src).gen_adoc(include_comments: true)
  end

  def test_gen_adoc_no_blank_line_opens_a_block
    src = "if ($pc == 1) {\n\n  x = 1;\n}\n"
    refute_includes pruned(src).gen_adoc(include_comments: true), "{\n\n"
  end

  def test_own_line_trailing_comment_prints_below
    src = "x = 1;\n\n# closing note\n"
    assert_equal "Bits<32> x;\nBits<32> y;\nx = 1;\n\n# closing note", pruned(src).gen_adoc(include_comments: true)
  end

  def test_own_line_trailing_comment_stays_on_its_line
    src = "x = 1;  # first\n         # second\ny = 2;"
    out = ts_ast(src).to_idl(include_comments: true)
    assert_includes out, "x = 1;  # first\n# second"
  end

  def test_blank_separated_own_line_trailing_comment_keeps_owner
    out = ts_ast("x = 1;\n# trails x\n\ny = 2;").to_idl(include_comments: true)
    stmts = ts_ast(out).stmts
    assert_equal ["# trails x"], stmts[0].trailing_comments.map { |c| c.to_idl.strip }
    assert_empty stmts[1].leading_comments
  end
end
