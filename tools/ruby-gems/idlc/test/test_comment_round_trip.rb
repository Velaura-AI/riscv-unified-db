# Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
# SPDX-License-Identifier: BSD-3-Clause-Clear

# frozen_string_literal: true

# Corpus round trip over every instruction operation() and CSR sw_read()/sw_write() body in the
# standard spec: the builder attaches every statement-level comment tree-sitter finds, and
# to_idl(include_comments: true), reparsed, yields the same comments in the same order, each
# still leading or trailing. Byte stability is not claimed (to_idl adds parentheses on each
# pass, unrelated to comments). Bodies that are blank are skipped: they build no AST.
# Comments inside expressions are out of scope (smorg spec 2026-12-01-idl-doc-comments-design.md)
# and excluded by STATEMENT_PARENTS.

require "minitest/autorun"
require "yaml"
require "tree_sitter"
require_relative "../lib/idlc"

class TestCommentRoundTrip < Minitest::Test
  SPEC = File.expand_path("../../../../spec/std/isa", __dir__)
  # tree-sitter parents under which a comment is statement-level
  STATEMENT_PARENTS = %i[source_file statement_list statement_block].freeze

  def self.bodies
    @bodies ||= begin
      out = []
      Dir.glob(File.join(SPEC, "inst/**/*.yaml")).sort.each do |f|
        op = YAML.load_file(f)["operation()"]
        out << ["#{File.basename(f)} operation()", op] if op.is_a?(String) && !op.strip.empty?
      end
      Dir.glob(File.join(SPEC, "csr/**/*.yaml")).sort.each do |f|
        data = YAML.load_file(f)
        out << ["#{File.basename(f)} sw_read()", data["sw_read()"]] if data["sw_read()"].is_a?(String) && !data["sw_read()"].strip.empty?
        (data["fields"] || {}).each do |name, field|
          w = field.is_a?(Hash) ? field["sw_write(csr_value)"] : nil
          out << ["#{File.basename(f)} #{name}.sw_write()", w] if w.is_a?(String) && !w.strip.empty?
        end
      end
      out
    end
  end

  def parse(src)
    parser = TreeSitter::Parser.new
    parser.language = Idl::TsParser.language
    tree = parser.parse_string(nil, src)
    [tree, Idl::TsAstBuilder.new(src).build(tree.root_node)]
  end

  def statement_comments(node, acc = [])
    node.each_named { |c| c.type == :comment && STATEMENT_PARENTS.include?(node.type) ? acc << c : statement_comments(c, acc) }
    acc
  end

  def attached(ast, acc = [])
    return acc if ast.nil?

    acc.concat(ast.leading_comments, ast.trailing_comments)
    ast.children.each { |c| attached(c, acc) }
    acc
  end

  def test_corpus_is_nonempty
    assert_operator self.class.bodies.size, :>, 500
  end

  def test_builder_attaches_every_statement_level_comment
    missing = self.class.bodies.filter_map do |label, src|
      tree, ast = parse(src)
      want = statement_comments(tree.root_node).size
      got = attached(ast).size
      "#{label}: #{got} attached, #{want} in source" unless want == got
    end
    assert_empty missing, missing.first(20).join("\n")
  end

  def placed(ast)
    attached_pairs(ast, [])
  end

  def attached_pairs(ast, acc)
    return acc if ast.nil?

    ast.leading_comments.each { |c| acc << [c.to_idl.strip, :leading] }
    ast.trailing_comments.each { |c| acc << [c.to_idl.strip, :trailing] }
    ast.children.each { |c| attached_pairs(c, acc) }
    acc
  end

  def test_to_idl_with_comments_keeps_every_comment_in_place
    bad = self.class.bodies.filter_map do |label, src|
      _, ast = parse(src)
      _, ast2 = parse(ast.to_idl(include_comments: true))
      "#{label}: comments moved or lost on reparse" unless placed(ast) == placed(ast2)
    end
    assert_empty bad, bad.first(20).join("\n")
  end
end
