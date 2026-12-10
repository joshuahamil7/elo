#!/usr/bin/env ruby
# elo.rb — Elo v4 compiler (3 passes, 5 arrays, 3 functions)
#
# Commands:
#   ruby elo.rb run     INPUT           # elo/ir/asm → bin → execute
#   ruby elo.rb compile INPUT [-o OUT]  # → .asm
#   ruby elo.rb ir      INPUT [-o OUT]  # → .ir
#   ruby elo.rb bin     INPUT [-o OUT]  # → binary
#   ruby elo.rb eval    "SOURCE"        # evaluate source string
#   ruby elo.rb repl                    # interactive
#
# Flags:
#   --from elo|ir|asm    force input format (default: auto)
#   --to   asm|ir|bin|run
#   --linux / --mac      target (default: auto-detect)
#   -o FILE              output path
#   -                    read from stdin

require 'set'
require 'open3'
require 'tmpdir'
require 'rbconfig'

module Elo
  # ═══════════════════════════════════════════════════════════════════
  # IR OPCODES (stable integers — never renumber; fixed-point ABI)
  # ═══════════════════════════════════════════════════════════════════
  OP_NOP       = 0
  OP_PUSH      = 1
  OP_LOAD      = 2
  OP_STORE     = 3
  OP_ADD       = 10
  OP_SUB       = 11
  OP_MUL       = 12
  OP_DIV       = 13
  OP_SQRT      = 14
  OP_SQ        = 15
  OP_NEG       = 16
  OP_ABS       = 17
  OP_DUP       = 20
  OP_DROP      = 21
  OP_SWAP      = 22
  OP_OVER      = 23
  OP_ROT       = 24
  OP_TUCK      = 25
  OP_GUARD     = 30
  OP_LABEL     = 31
  OP_JMP       = 32
  OP_CMP_EQ    = 40
  OP_CMP_NE    = 41
  OP_CMP_LT    = 42
  OP_CMP_LE    = 43
  OP_CMP_GT    = 44
  OP_CMP_GE    = 45
  OP_PRINT_NUM = 50
  OP_PRINT_STR = 51
  OP_SIN       = 60
  OP_COS       = 61
  OP_TAN       = 62
  OP_EXP       = 63
  OP_LN        = 64
  OP_LOG10     = 65
  OP_POW       = 66
  OP_FMOD      = 67
  OP_ADDR_OF   = 70
  OP_DEREF     = 71
  OP_STORE_PTR = 72
  OP_PTR_ADD   = 73
  OP_PTR_DIFF  = 74
  OP_MEM_ALLOC = 75
  OP_MEM_FREE  = 76
  OP_BUF_NEW   = 77
  OP_BUF_GET   = 78
  OP_BUF_SET   = 79
  OP_BUF_FREE  = 80
  OP_SYS_ARG   = 81
  OP_SYS_FAIL  = 82
  OP_PUSH_STR  = 100

  OPCODE_MAP = {
    push: OP_PUSH, push_str: OP_PUSH_STR, load: OP_LOAD, store: OP_STORE,
    add: OP_ADD, sub: OP_SUB, mul: OP_MUL, div: OP_DIV, sqrt: OP_SQRT,
    sq: OP_SQ, neg: OP_NEG, abs: OP_ABS,
    dup: OP_DUP, drop: OP_DROP, swap: OP_SWAP, over: OP_OVER,
    rot: OP_ROT, tuck: OP_TUCK,
    guard: OP_GUARD, label: OP_LABEL, jmp: OP_JMP,
    cmp_eq: OP_CMP_EQ, cmp_ne: OP_CMP_NE, cmp_lt: OP_CMP_LT,
    cmp_le: OP_CMP_LE, cmp_gt: OP_CMP_GT, cmp_ge: OP_CMP_GE,
    print_num: OP_PRINT_NUM, print_str: OP_PRINT_STR,
    sin: OP_SIN, cos: OP_COS, tan: OP_TAN, exp: OP_EXP,
    log: OP_LN, log10: OP_LOG10, pow: OP_POW, fmod: OP_FMOD,
    addr_of: OP_ADDR_OF, deref: OP_DEREF, store_ptr: OP_STORE_PTR,
    ptr_add: OP_PTR_ADD, ptr_diff: OP_PTR_DIFF,
    mem_alloc: OP_MEM_ALLOC, mem_free: OP_MEM_FREE,
    buf_new: OP_BUF_NEW, buf_get: OP_BUF_GET,
    buf_set: OP_BUF_SET, buf_free: OP_BUF_FREE,
    sys_arg: OP_SYS_ARG, sys_fail: OP_SYS_FAIL,
  }.freeze

  # ═══════════════════════════════════════════════════════════════════
  # UNITS — 7-dim physical + software
  # ═══════════════════════════════════════════════════════════════════
  UNITS = {
    "m"=>[1,0,0,0,0,0,0], "kg"=>[0,1,0,0,0,0,0], "s"=>[0,0,1,0,0,0,0],
    "A"=>[0,0,0,1,0,0,0], "K"=>[0,0,0,0,1,0,0], "mol"=>[0,0,0,0,0,1,0],
    "cd"=>[0,0,0,0,0,0,1],
    "N"=>[1,1,-2,0,0,0,0], "J"=>[2,1,-2,0,0,0,0], "W"=>[2,1,-3,0,0,0,0],
    "Pa"=>[-1,1,-2,0,0,0,0], "Hz"=>[0,0,-1,0,0,0,0], "C"=>[0,0,1,1,0,0,0],
    "V"=>[2,1,-3,-1,0,0,0], "F"=>[-2,-1,4,2,0,0,0],
    "bit"=>[0,1,0,0,0,0,0], "byte"=>[0,1,0,0,0,0,0],
    "qword"=>[0,1,0,0,0,0,0], "KB"=>[0,1,0,0,0,0,0],
    "tick"=>[0,0,1,0,0,0,0], "ptr"=>[0,0,0,1,0,0,0],
    "flag"=>[0,0,0,0,1,0,0], "char"=>[0,0,0,0,0,1,0],
    "slot"=>[1,0,0,0,0,0,0],
  }.freeze
  SCALES = {
    "km"=>1e3, "cm"=>1e-2, "mm"=>1e-3, "g"=>1e-3, "min"=>60.0, "h"=>3600.0,
    "bit"=>0.125, "byte"=>1.0, "qword"=>8.0, "KB"=>1024.0,
  }.freeze
  RESERVED = Set.new(UNITS.keys + SCALES.keys + %w[pi e true false])

  # ═══════════════════════════════════════════════════════════════════
  # SHAPE
  # ═══════════════════════════════════════════════════════════════════
  Shape = Struct.new(:dims, :scale, :str) do
    def self.scalar; new([0]*7, 1.0, nil); end
    def self.string(s); new([0]*7, 1.0, s); end
    def self.q(dims, scale = 1.0); new(dims.dup, scale, nil); end
    def is_str?; !str.nil?; end
    def is_ptr?; dims == [0,0,0,1,0,0,0] && !is_str?; end
    def is_byte?; dims == [0,1,0,0,0,0,0] && !is_str?; end
    def dims_eq?(o); dims == o.dims; end
    def copy; Shape.new(dims.dup, scale, str); end
  end

  # ═══════════════════════════════════════════════════════════════════
  # LEXER
  # ═══════════════════════════════════════════════════════════════════
  TOK = Struct.new(:type, :text, :val, :line)

  class Lexer
    SYMS = %w[<=? >=? ==? !=? <? >? <= >= == != := : { } | ? @ ! & = ; , [ ] ( ) -- -> + - * / ^ < >]
    SYMS.sort_by! { |s| -s.length }

    def initialize(src); @src, @pos, @line, @toks = src, 0, 1, []; end

    def run
      while @pos < @src.size
        c = @src[@pos]
        if c =~ /\s/
          @line += 1 if c == "\n"; @pos += 1
        elsif c == ';'
          @toks << TOK.new(:term, ';', nil, @line); @pos += 1
          @pos += 1 while @pos < @src.size && @src[@pos] != "\n"
        elsif c == '#' || @src[@pos,2] == '//'
          @pos += 1 while @pos < @src.size && @src[@pos] != "\n"
        elsif c == '"' then lex_str
        elsif @src[@pos,2] == '0x' then lex_hex
        elsif @src[@pos,2] == '0b' then lex_bin
        elsif c =~ /[0-9]/ || (c == '-' && @src[@pos+1] =~ /[0-9]/) then lex_num
        elsif c =~ /[a-zA-Z_?]/ then lex_id
        else lex_sym
        end
      end
      @toks << TOK.new(:eof, '', nil, @line)
      @toks
    end

    def lex_num
      s = @pos; @pos += 1 if @src[@pos] == '-'
      @pos += 1 while @pos < @src.size && @src[@pos] =~ /[0-9]/
      if @pos < @src.size && @src[@pos] == '.'
        @pos += 1; @pos += 1 while @pos < @src.size && @src[@pos] =~ /[0-9]/
      end
      if @pos < @src.size && @src[@pos] =~ /[eE]/
        @pos += 1; @pos += 1 if @pos < @src.size && @src[@pos] =~ /[+-]/
        @pos += 1 while @pos < @src.size && @src[@pos] =~ /[0-9]/
      end
      txt = @src[s...@pos]
      @toks << TOK.new(:num, txt, txt.to_f, @line)
    end

    def lex_hex
      s = @pos; @pos += 2
      @pos += 1 while @pos < @src.size && @src[@pos] =~ /[0-9a-fA-F]/
      txt = @src[s...@pos]
      @toks << TOK.new(:num, txt, txt[2..].to_i(16).to_f, @line)
    end

    def lex_bin
      s = @pos; @pos += 2
      @pos += 1 while @pos < @src.size && @src[@pos] =~ /[01]/
      txt = @src[s...@pos]
      @toks << TOK.new(:num, txt, txt[2..].to_i(2).to_f, @line)
    end

    def lex_str
      @pos += 1; buf = +""
      while @pos < @src.size && @src[@pos] != '"'
        if @src[@pos] == "\\" && @pos+1 < @src.size
          c = @src[@pos+1]
          buf << ({'n'=>"\n",'t'=>"\t",'r'=>"\r",'0'=>"\0",'\\'=>'\\','"'=>'"'}[c] || c)
          @pos += 2
        else
          buf << @src[@pos]; @pos += 1
        end
      end
      @pos += 1
      @toks << TOK.new(:str, buf, nil, @line)
    end

    def lex_id
      s = @pos
      @pos += 1 while @pos < @src.size && @src[@pos] =~ /[a-zA-Z0-9_-]/
      name = @src[s...@pos]
      if @pos < @src.size && @src[@pos] == ':' && @src[@pos+1] =~ /[a-zA-Z]/
        @pos += 1; ns = @pos
        @pos += 1 while @pos < @src.size && @src[@pos] =~ /[a-zA-Z0-9_-]/
        @toks << TOK.new(:ns, name + ':' + @src[ns...@pos], nil, @line)
        return
      end
      @toks << TOK.new(:id, name, nil, @line)
    end

    def lex_sym
      SYMS.each do |sym|
        next unless @src[@pos, sym.length] == sym
        type = case sym
               when '<?', '<'   then :cmp_lt
               when '<=?', '<=' then :cmp_le
               when '>?', '>'   then :cmp_gt
               when '>=?', '>=' then :cmp_ge
               when '==?'       then :cmp_eq
               when '!=?'       then :cmp_ne
               else :sym
               end
        @toks << TOK.new(type, sym, nil, @line)
        @pos += sym.length
        return
      end
      @toks << TOK.new(:sym, @src[@pos], nil, @line); @pos += 1
    end
  end

  # ═══════════════════════════════════════════════════════════════════
  # OPCODE TABLE (constant)
  # ═══════════════════════════════════════════════════════════════════
  OPCODES = {
    "+"    => { arity: 2, effect: :add,    emit: :add },
    "-"    => { arity: 2, effect: :sub,    emit: :sub },
    "*"    => { arity: 2, effect: :mul,    emit: :mul },
    "/"    => { arity: 2, effect: :div,    emit: :div },
    "^"    => { arity: 2, effect: :pow,    emit: :pow },
    "mod"  => { arity: 2, effect: :mod,    emit: :fmod },
    "sqrt" => { arity: 1, effect: :sqrt,   emit: :sqrt },
    "sq"   => { arity: 1, effect: :sq,     emit: :sq },
    "neg"  => { arity: 1, effect: :same,   emit: :neg },
    "abs"  => { arity: 1, effect: :same,   emit: :abs },
    "dup"  => { arity: 1, effect: :dup,    emit: :dup },
    "drop" => { arity: 1, effect: :drop,   emit: :drop },
    "swap" => { arity: 2, effect: :swap,   emit: :swap },
    "over" => { arity: 2, effect: :over,   emit: :over },
    "rot"  => { arity: 3, effect: :rot,    emit: :rot },
    "tuck" => { arity: 2, effect: :tuck,   emit: :tuck },
    "sin"  => { arity: 1, effect: :scalar, emit: :sin },
    "cos"  => { arity: 1, effect: :scalar, emit: :cos },
    "tan"  => { arity: 1, effect: :scalar, emit: :tan },
    "exp"  => { arity: 1, effect: :scalar, emit: :exp },
    "ln"   => { arity: 1, effect: :scalar, emit: :log },
    "log10"=> { arity: 1, effect: :scalar, emit: :log10 },
    "<"    => { arity: 2, effect: :cmp,    emit: :cmp_lt },
    "<="   => { arity: 2, effect: :cmp,    emit: :cmp_le },
    ">"    => { arity: 2, effect: :cmp,    emit: :cmp_gt },
    ">="   => { arity: 2, effect: :cmp,    emit: :cmp_ge },
    "=="   => { arity: 2, effect: :cmp,    emit: :cmp_eq },
    "!="   => { arity: 2, effect: :cmp,    emit: :cmp_ne },
    "<?"   => { arity: 2, effect: :cmp,    emit: :cmp_lt },
    "<=?"  => { arity: 2, effect: :cmp,    emit: :cmp_le },
    ">?"   => { arity: 2, effect: :cmp,    emit: :cmp_gt },
    ">=?"  => { arity: 2, effect: :cmp,    emit: :cmp_ge },
    "==?"  => { arity: 2, effect: :cmp,    emit: :cmp_eq },
    "!=?"  => { arity: 2, effect: :cmp,    emit: :cmp_ne },
    "."    => { arity: 1, effect: :print,  emit: :print },
    "?"    => { arity: 1, effect: :guard,  emit: :guard },
    "@"    => { arity: 1, effect: :deref,  emit: :deref },
    "!"    => { arity: 2, effect: :store,  emit: :store_ptr },
  }.freeze

  NAMESPACED = {
    "mem:alloc" => { arity: 1, effect: :mem_alloc,  emit: :mem_alloc },
    "mem:free"  => { arity: 1, effect: :mem_free,   emit: :mem_free },
    "ptr:add"   => { arity: 2, effect: :ptr_add,    emit: :ptr_add },
    "ptr:diff"  => { arity: 2, effect: :ptr_diff,   emit: :ptr_diff },
    "buf:new"   => { arity: 1, effect: :buf_new,    emit: :buf_new },
    "buf:get"   => { arity: 2, effect: :buf_get,    emit: :buf_get },
    "buf:set"   => { arity: 3, effect: :buf_set,    emit: :buf_set },
    "buf:free"  => { arity: 1, effect: :buf_free,   emit: :buf_free },
    "sys:arg"   => { arity: 0, effect: :sys_arg,    emit: :sys_arg },
    "sys:fail"  => { arity: 1, effect: :sys_fail,   emit: :sys_fail },
  }.freeze

  # ═══════════════════════════════════════════════════════════════════
  # CATALOG
  # ═══════════════════════════════════════════════════════════════════
  class Catalog
    W_VAL = :val; W_CONST = :const; W_VAR = :var
    W_FN = :fn;   W_UNIT = :unit

    attr_reader :w_name, :w_kind, :w_op, :w_aux, :w_dims, :w_scale
    attr_reader :ir_op, :ir_arg, :ir_sp
    attr_reader :consts, :strings, :fmts, :fn_bodies
    attr_reader :loaded, :nvars, :peak

    def initialize
      @w_name = []; @w_kind = []; @w_op = []; @w_aux = []
      @w_dims = []; @w_scale = []; @nw = 0

      @ir_op = []; @ir_arg = []; @ir_sp = []; @ni = 0

      @consts = []; @strings = []; @fmts = []
      @fmt_map = {}
      @fn_bodies = []

      @loaded = Set.new
      @nvars = 0; @peak = 0
    end

    def add_word(name, kind, op: 0, aux: 0, dims: [0]*7, scale: 1.0)
      i = @nw
      @w_name[i] = name; @w_kind[i] = kind
      @w_op[i] = op; @w_aux[i] = aux
      @w_dims[i] = dims; @w_scale[i] = scale
      @nw += 1; i
    end

    def find_word(name)
      (@nw - 1).downto(0) { |i| return i if @w_name[i] == name }
      -1
    end

    def emit(op, arg: 0, sp: 0)
      int = OPCODE_MAP[op] or raise "unknown opcode: #{op}"
      @ir_op[@ni] = int; @ir_arg[@ni] = arg; @ir_sp[@ni] = sp
      @ni += 1; @ni - 1
    end

    def add_const(v)
      idx = @consts.index(v); return idx if idx
      @consts << v; @consts.size - 1
    end

    def add_string(s)
      idx = @strings.index(s); return idx if idx
      @strings << s; @strings.size - 1
    end

    def add_fmt(dims, scale)
      key = dims.join(",") + "|" + scale.to_s
      return @fmt_map[key] if @fmt_map[key]
      idx = @fmts.size
      @fmt_map[key] = idx
      @fmts << { dims: dims.dup, scale: scale }
      idx
    end

    def alloc_var; s = @nvars; @nvars += 1; s; end
    def bump(n); @peak = n if n > @peak; end
    def nw; @nw; end
    def ni; @ni; end

    def ir_save(path)
      data = {
        magic: "ELOIR1",
        words: [@w_name, @w_kind, @w_op, @w_aux, @w_dims, @w_scale],
        ir:    [@ir_op, @ir_arg, @ir_sp],
        pools: [@consts, @strings, @fmts],
        meta:  { nw: @nw, ni: @ni, nvars: @nvars, peak: @peak }
      }
      File.binwrite(path, Marshal.dump(data))
    end

    def ir_load(path)
      data = Marshal.load(File.binread(path))
      @w_name, @w_kind, @w_op, @w_aux, @w_dims, @w_scale = data[:words]
      @ir_op, @ir_arg, @ir_sp = data[:ir]
      @consts, @strings, @fmts = data[:pools]
      @nw = data[:meta][:nw]; @ni = data[:meta][:ni]
      @nvars = data[:meta][:nvars]; @peak = data[:meta][:peak]
      @fn_bodies = []
      @fmt_map = {}
      @fmts.each_with_index { |f, i|
        @fmt_map[f[:dims].join(",") + "|" + f[:scale].to_s] = i
      }
      @loaded = Set.new
    end
  end

  # ═══════════════════════════════════════════════════════════════════
  # PARSER
  # ═══════════════════════════════════════════════════════════════════
  class Parser
    attr_reader :cat

    def initialize
      @cat = Catalog.new
      @shapes = []
      @fail = []
      @inline = 0
      @cur_path = "<repl>"
    end

    def parse_file(path)
      abs = File.expand_path(path)
      raise "file not found: #{path}" unless File.exist?(abs)
      parse_source(File.read(abs), path: abs)
    end

    def parse_source(src, path: "<repl>")
      toks = Lexer.new(src).run
      @cur_path = path
      @toks = toks; @i = 0
      while @i < @toks.size && @toks[@i].type != :eof
        dispatch(@toks[@i])
      end
      @cat
    end

    def dispatch(tok)
      case tok.type
      when :num then emit_push(tok)
      when :str then emit_push_str(tok)
      when :id  then emit_word(tok)
      when :ns  then emit_ns(tok)
      when :sym then emit_sym(tok)
      when :cmp_lt then emit_op("<", tok)
      when :cmp_le then emit_op("<=", tok)
      when :cmp_gt then emit_op(">", tok)
      when :cmp_ge then emit_op(">=", tok)
      when :cmp_eq then emit_op("==", tok)
      when :cmp_ne then emit_op("!=", tok)
      when :term then @i += 1
      when :eof  then @i += 1
      else raise "unexpected: #{tok.inspect}"
      end
    end

    def emit_push(tok)
      value = tok.val; @i += 1
      dims, scale, consumed = consume_units
      @i += consumed
      sp = @shapes.size
      @shapes << Shape.q(dims, scale)
      @cat.bump(@shapes.size)
      cidx = @cat.add_const(value * scale)
      @cat.emit(:push, arg: cidx, sp: sp)
    end

    def emit_push_str(tok)
      @i += 1
      sp = @shapes.size
      sidx = @cat.add_string(tok.text)
      @shapes << Shape.string(tok.text)
      @cat.bump(@shapes.size)
      @cat.emit(:push_str, arg: sidx, sp: sp)
    end

    # FIX: only consume `/` or `*` as unit separator if next token is also a unit
    def consume_units
      dims = [0]*7; scale = 1.0; consumed = 0; sign = 1
      while @i + consumed < @toks.size
        t = @toks[@i + consumed]
        break unless t.type == :id
        ud = lookup_unit(t.text)
        break unless ud

        ud[:dims].each_with_index { |e, k| dims[k] += e * sign }
        scale *= ud[:scale] ** sign
        consumed += 1

        # optional exponent: m^2, m^(1/2)
        if @i + consumed < @toks.size &&
           @toks[@i + consumed].type == :sym &&
           @toks[@i + consumed].text == "^"
          consumed += 1
          pow = (@toks[@i + consumed]&.val || 1).to_i
          consumed += 1
          ud[:dims].each_with_index { |e, k| dims[k] += e * sign * (pow - 1) }
          scale *= ud[:scale] ** (sign * (pow - 1))
        end

        # separator: only if next token is ALSO a unit
        if @i + consumed < @toks.size &&
           @toks[@i + consumed].type == :sym &&
           %w[/ *].include?(@toks[@i + consumed].text)
          sep = @toks[@i + consumed].text
          next_tok = @toks[@i + consumed + 1]
          next_is_unit = next_tok && next_tok.type == :id && lookup_unit(next_tok.text)
          break unless next_is_unit
          sign = (sep == "/" ? -1 : 1)
          consumed += 1
        else
          break
        end
      end
      [dims, scale, consumed]
    end

    def lookup_unit(name)
      return nil unless name
      if UNITS[name]
        return { dims: UNITS[name], scale: SCALES[name] || 1.0 }
      end
      idx = @cat.find_word(name)
      if idx >= 0 && @cat.w_kind[idx] == Catalog::W_UNIT
        return { dims: @cat.w_dims[idx], scale: @cat.w_scale[idx] }
      end
      nil
    end

    def emit_word(tok)
      name = tok.text
      idx = @cat.find_word(name)
      if idx >= 0
        apply_user(idx)
      elsif OPCODES[name]
        emit_op(name, tok)
      elsif @toks[@i+1]&.type == :sym && (@toks[@i+1].text == "=" || @toks[@i+1].text == ":=")
        emit_store(name, @toks[@i+1].text)
      else
        raise "unknown word: #{name}"
      end
    end

    def emit_ns(tok)
      name = tok.text
      raise "unknown ns: #{name}" unless NAMESPACED[name]
      spec = NAMESPACED[name]
      arity = spec[:arity]
      raise "#{name}: underflow" if @shapes.size < arity
      sp = @shapes.size
      ins = arity > 0 ? @shapes.pop(arity).reverse : []
      out = apply_rule(spec[:effect], ins, name)
      out.each { |s| @shapes << s }
      @cat.bump(@shapes.size)
      @cat.emit(spec[:emit], arg: 0, sp: sp)
      @i += 1
    end

    def emit_sym(tok)
      case tok.text
      when ":" then emit_decl
      when "{" then emit_block
      when "&" then emit_addr
      when ".", "?", "@", "!" then emit_op(tok.text, tok)
      when ";" then @i += 1
      when ",", ")", "|" then raise "unexpected: #{tok.text}"
      when "+", "-", "*", "/", "^", "mod" then emit_op(tok.text, tok)
      else raise "unexpected sym: #{tok.text}"
      end
    end

    def apply_user(idx)
      kind = @cat.w_kind[idx]
      case kind
      when Catalog::W_VAL, Catalog::W_CONST
        sp = @shapes.size
        shape = Shape.q(@cat.w_dims[idx], @cat.w_scale[idx])
        @shapes << shape; @cat.bump(@shapes.size)
        @cat.emit(:push, arg: @cat.w_op[idx], sp: sp)
        @i += 1
      when Catalog::W_UNIT
        sp = @shapes.size
        shape = Shape.q(@cat.w_dims[idx], @cat.w_scale[idx])
        @shapes << shape; @cat.bump(@shapes.size)
        cidx = @cat.add_const(@cat.w_scale[idx])
        @cat.emit(:push, arg: cidx, sp: sp)
        @i += 1
      when Catalog::W_VAR
        sp = @shapes.size
        shape = Shape.q(@cat.w_dims[idx], @cat.w_scale[idx])
        @shapes << shape; @cat.bump(@shapes.size)
        @cat.emit(:load, arg: @cat.w_op[idx], sp: sp)
        @i += 1
      when Catalog::W_FN
        expand_fn(idx); @i += 1
      else raise "cannot resolve"
      end
    end

    def expand_fn(idx)
      @inline += 1
      raise "inline depth exceeded (recursion?)" if @inline > 32
      body = @cat.fn_bodies[@cat.w_op[idx]]
      saved = [@toks, @i]
      @toks = body; @i = 0
      while @i < @toks.size && @toks[@i].type != :eof
        dispatch(@toks[@i])
      end
      @toks, @i = saved
      @inline -= 1
    end

    def emit_op(name, tok)
      spec = OPCODES[name] or raise "not op: #{name}"
      arity = spec[:arity]
      raise "#{name}: underflow" if @shapes.size < arity
      sp = @shapes.size
      ins = arity > 0 ? @shapes.pop(arity).reverse : []
      out = apply_rule(spec[:effect], ins, name)
      out.each { |s| @shapes << s }
      @cat.bump(@shapes.size)
      if spec[:effect] == :print
        s = ins[0]
        if s.is_str?
          @cat.emit(:print_str, sp: sp)
        else
          fmt = @cat.add_fmt(s.dims, s.scale)
          @cat.emit(:print_num, arg: fmt, sp: sp)
        end
      else
        @cat.emit(spec[:emit], arg: 0, sp: sp)
      end
      @i += 1
    end

    def apply_rule(effect, ins, name = nil)
      case effect
      when :add, :sub
        a, b = ins
        raise "#{name}: dims mismatch" unless a.dims_eq?(b)
        [Shape.q(a.dims, a.scale)]
      when :mul
        a, b = ins
        [Shape.q(a.dims.zip(b.dims).map { |x,y| x+y }, a.scale * b.scale)]
      when :div
        a, b = ins
        [Shape.q(a.dims.zip(b.dims).map { |x,y| x-y }, a.scale / b.scale)]
      when :sqrt
        a = ins[0]
        [Shape.q(a.dims.map { |d| d / 2 }, Math.sqrt(a.scale))]
      when :sq
        a = ins[0]
        [Shape.q(a.dims.map { |d| d * 2 }, a.scale * a.scale)]
      when :pow, :mod, :same then [ins[0].copy]
      when :dup then [ins[0], ins[0].copy]
      when :drop then []
      when :swap then [ins[1], ins[0]]
      when :over then [ins[1], ins[0], ins[1].copy]
      when :rot then [ins[0], ins[2], ins[1]]
      when :tuck then [ins[1], ins[0], ins[1].copy]
      when :scalar
        raise "#{name}: requires scalar" unless ins[0].dims.all?(&:zero?)
        [Shape.scalar]
      when :cmp then [Shape.scalar]
      when :print then []
      when :guard then []
      when :deref then [Shape.scalar]
      when :store then []
      when :mem_alloc
        raise "mem:alloc requires byte" unless ins[0].is_byte?
        [Shape.q([0,0,0,1,0,0,0])]
      when :mem_free
        raise "mem:free requires ptr" unless ins[0].is_ptr?
        []
      when :ptr_add
        raise "ptr:add requires byte" unless ins[0].is_byte?
        raise "ptr:add requires ptr" unless ins[1].is_ptr?
        [Shape.q([0,0,0,1,0,0,0])]
      when :ptr_diff
        raise "ptr:diff requires 2 ptrs" unless ins[0].is_ptr? && ins[1].is_ptr?
        [Shape.q([0,1,0,0,0,0,0])]
      when :buf_new then [Shape.q([0,0,0,1,0,0,0])]
      when :buf_get
        raise "buf:get needs idx, ptr" unless ins[0].dims.all?(&:zero?) && ins[1].is_ptr?
        [Shape.scalar]
      when :buf_set
        raise "buf:set needs ptr, idx" unless ins[0].is_ptr? && ins[1].dims.all?(&:zero?)
        []
      when :buf_free then []
      when :sys_arg then [Shape.string("")]
      when :sys_fail then []
      else raise "unknown effect: #{effect}"
      end
    end

    def emit_decl
      @i += 1
      kw = @toks[@i]&.text; @i += 1
      case kw
      when "val"    then decl_val(:val)
      when "const"  then decl_val(:const)
      when "var"    then decl_var
      when "fn"     then decl_fn
      when "dim", "type", "unit" then decl_unit
      when "struct" then decl_struct
      when "load"   then decl_load
      when "export", "enforce" then skip_term
      when "cycle"  then skip_block
      else raise "unknown decl: :#{kw}"
      end
    end

    def decl_val(kind)
      name = @toks[@i]&.text; @i += 1
      raise "expected name" unless name
      start = @i
      @i += 1 while @i < @toks.size && @toks[@i].type != :term && @toks[@i].type != :eof
      val_tok = @toks[start]
      raise "expected number" unless val_tok&.type == :num
      value = val_tok.val
      saved = @i; @i = start + 1
      dims, scale, _ = consume_units
      @i = saved
      cidx = @cat.add_const(value * scale)
      wkind = kind == :val ? Catalog::W_VAL : Catalog::W_CONST
      @cat.add_word(name, wkind, op: cidx, dims: dims, scale: scale)
      @i += 1 if @toks[@i]&.type == :term
    end

    def decl_var
      name = @toks[@i]&.text; @i += 1
      raise "expected name" unless name
      slot = @cat.alloc_var
      @cat.add_word(name, Catalog::W_VAR, op: slot)
      skip_term
    end

    def decl_fn
      name = @toks[@i]&.text; @i += 1
      raise "expected name" unless name
      if @toks[@i]&.type == :sym && @toks[@i].text == "("
        depth = 1; @i += 1
        while @i < @toks.size && depth > 0
          depth += 1 if @toks[@i].type == :sym && @toks[@i].text == "("
          depth -= 1 if @toks[@i].type == :sym && @toks[@i].text == ")"
          @i += 1
        end
      end
      raise "expected {" unless @toks[@i]&.type == :sym && @toks[@i].text == "{"
      depth = 1; j = @i + 1
      while j < @toks.size && depth > 0
        depth += 1 if @toks[j].type == :sym && @toks[j].text == "{"
        depth -= 1 if @toks[j].type == :sym && @toks[j].text == "}"
        j += 1
      end
      body = @toks[@i + 1...j - 1] + [TOK.new(:eof, "", nil, 0)]
      bidx = @cat.fn_bodies.size
      @cat.fn_bodies << body
      @cat.add_word(name, Catalog::W_FN, op: bidx)
      @i = j
      @i += 1 if @toks[@i]&.type == :term
    end

    def decl_unit
      name = @toks[@i]&.text; @i += 1
      @i += 1 if @toks[@i]&.type == :num
      ud = lookup_unit(@toks[@i]&.text)
      if ud
        @cat.add_word(name, Catalog::W_UNIT, dims: ud[:dims], scale: ud[:scale])
      end
      skip_term
    end

    def decl_struct
      name = @toks[@i]&.text; @i += 1
      while @i < @toks.size && !(@toks[@i].type == :sym && @toks[@i].text == "{")
        @i += 1
      end
      @i += 1
      fields = []
      while @i < @toks.size && !(@toks[@i].type == :sym && @toks[@i].text == "}")
        if @toks[@i].type == :id
          fname = @toks[@i].text; @i += 1
          @i += 1 if @toks[@i]&.type == :sym && @toks[@i].text == ":"
          fields << fname
        end
        @i += 1
      end
      @i += 1; skip_term
      bdims = [0,1,0,0,0,0,0]
      size_idx = @cat.add_const((fields.size * 8).to_f)
      @cat.add_word("#{name}:size", Catalog::W_VAL, op: size_idx, dims: bdims)
      fields.each_with_index do |f, fi|
        cidx = @cat.add_const((fi * 8).to_f)
        @cat.add_word("#{name}:#{f}", Catalog::W_VAL, op: cidx, dims: bdims)
      end
    end

    def decl_load
      path_tok = @toks[@i]; @i += 1
      path = path_tok.text
      skip_term
      abs = File.expand_path(path, File.dirname(@cur_path))
      return if @cat.loaded.include?(abs)
      @cat.loaded << abs
      raise "load not found: #{abs}" unless File.exist?(abs)
      lib_toks = Lexer.new(File.read(abs)).run
      saved = [@toks, @i, @cur_path]
      @toks = lib_toks; @i = 0; @cur_path = abs
      while @i < @toks.size && @toks[@i].type != :eof
        dispatch(@toks[@i])
      end
      @toks, @i, @cur_path = saved
    end

    def skip_term
      @i += 1 while @i < @toks.size && @toks[@i].type != :term && @toks[@i].type != :eof
      @i += 1 if @toks[@i]&.type == :term
    end

    def skip_block
      @i += 1 while @i < @toks.size && !(@toks[@i].type == :sym && @toks[@i].text == "{")
      return unless @toks[@i]
      depth = 1; @i += 1
      while @i < @toks.size && depth > 0
        depth += 1 if @toks[@i].type == :sym && @toks[@i].text == "{"
        depth -= 1 if @toks[@i].type == :sym && @toks[@i].text == "}"
        @i += 1
      end
      @i += 1 if @toks[@i]&.type == :term
    end

    def emit_store(name, op)
      raise "reserved: #{name}" if RESERVED.include?(name)
      raise "store: stack empty" if @shapes.empty?
      idx = @cat.find_word(name)
      if idx < 0 || @cat.w_kind[idx] != Catalog::W_VAR
        if op == ":="
          slot = @cat.alloc_var
          idx = @cat.add_word(name, Catalog::W_VAR, op: slot)
        else
          raise "undeclared: #{name}"
        end
      end
      sp = @shapes.size
      shape = @shapes.pop
      @cat.emit(:store, arg: @cat.w_op[idx], sp: sp)
      @cat.w_dims[idx] = shape.dims
      @cat.w_scale[idx] = shape.scale
      @i += 2
    end

    def emit_addr
      name = @toks[@i + 1]&.text
      raise "&: expected id" unless name
      idx = @cat.find_word(name)
      raise "&: unknown var" if idx < 0
      raise "&: not var" unless @cat.w_kind[idx] == Catalog::W_VAR
      sp = @shapes.size
      pdims = [0,0,0,1,0,0,0]
      @shapes << Shape.q(pdims); @cat.bump(@shapes.size)
      @cat.emit(:addr_of, arg: @cat.w_op[idx], sp: sp)
      @i += 2
    end

    def emit_block
      i = @i + 1; depth = 1; start = i
      while i < @toks.size && depth > 0
        depth += 1 if @toks[i].type == :sym && @toks[i].text == "{"
        depth -= 1 if @toks[i].type == :sym && @toks[i].text == "}"
        break if depth == 0
        i += 1
      end
      bs, be = start, i
      i += 1
      is_loop = @toks[i]&.type == :id && @toks[i].text == "loop"
      i += 1 if is_loop
      has_chain = !is_loop && @toks[i]&.type == :sym && @toks[i].text == "|"

      if is_loop
        emit_loop(bs, be); @i = i
      elsif has_chain
        emit_chain(bs, be, i)
      else
        emit_plain(bs, be); @i = i
      end
    end

    def emit_plain(bs, be)
      entry_sp = @shapes.size
      done = "L_done_#{@cat.ni}"
      @fail.push(done)
      saved = [@toks, @i]
      @toks = @toks[bs...be] + [TOK.new(:eof, "", nil, 0)]; @i = 0
      while @i < @toks.size && @toks[@i].type != :eof
        dispatch(@toks[@i])
      end
      @toks, @i = saved
      @fail.pop
      @shapes = @shapes[0...entry_sp]
      @cat.emit(:label, arg: done, sp: entry_sp)
    end

    def emit_loop(bs, be)
      entry_sp = @shapes.size
      top = "L_top_#{@cat.ni}"; done = "L_done_#{@cat.ni}"
      @cat.emit(:label, arg: top, sp: entry_sp)
      @fail.push(done)
      saved = [@toks, @i]
      @toks = @toks[bs...be] + [TOK.new(:eof, "", nil, 0)]; @i = 0
      while @i < @toks.size && @toks[@i].type != :eof
        dispatch(@toks[@i])
      end
      @toks, @i = saved
      @fail.pop
      @shapes = @shapes[0...entry_sp]
      @cat.emit(:jmp, arg: top, sp: entry_sp)
      @cat.emit(:label, arg: done, sp: entry_sp)
    end

    def emit_chain(bs, be, i)
      blocks = [{ s: bs, e: be }]
      while @toks[i]&.type == :sym && @toks[i].text == "|"
        i += 1
        raise "expected { after |" unless @toks[i]&.type == :sym && @toks[i].text == "{"
        i += 1
        s = i; depth = 1
        while i < @toks.size && depth > 0
          depth += 1 if @toks[i].type == :sym && @toks[i].text == "{"
          depth -= 1 if @toks[i].type == :sym && @toks[i].text == "}"
          break if depth == 0
          i += 1
        end
        blocks << { s: s, e: i }
        i += 1
      end
      @i = i
      entry_sp = @shapes.size
      done = "L_chain_done_#{@cat.ni}"
      blocks.each_with_index do |blk, idx|
        is_last = idx == blocks.size - 1
        fail_lbl = is_last ? done : "L_chain_#{idx}_#{@cat.ni}"
        @fail.push(fail_lbl)
        saved = [@toks, @i]
        @toks = @toks[blk[:s]...blk[:e]] + [TOK.new(:eof, "", nil, 0)]; @i = 0
        while @i < @toks.size && @toks[@i].type != :eof
          dispatch(@toks[@i])
        end
        @toks, @i = saved
        @fail.pop
        @shapes = @shapes[0...entry_sp]
        unless is_last
          @cat.emit(:jmp, arg: done, sp: entry_sp)
          @cat.emit(:label, arg: fail_lbl, sp: entry_sp)
        end
      end
      @cat.emit(:label, arg: done, sp: entry_sp)
    end
  end

  # ═══════════════════════════════════════════════════════════════════
  # EMITTER
  # ═══════════════════════════════════════════════════════════════════
  class Emitter
    def initialize(cat, target: :linux)
      @cat = cat; @target = target
    end

    def c_sym(n); @target == :mac ? "_#{n}" : n; end
    def c_plt; @target == :mac ? "" : " wrt ..plt"; end

    def fmt_f64(v)
      return "0.0" if v == 0.0
      v == v.to_i && v.abs < 1e15 ? "#{v.to_i}.0" : "%.17g" % v
    end

    def fmt_str(dims, scale)
      return "%g" if dims.all?(&:zero?)
      UNITS.each do |name, ud|
        next unless ud == dims
        next if SCALES[name] && SCALES[name] != 1.0
        return "%g #{name}"
      end
      base = %w[m kg s A K mol cd]
      num, den = [], []
      dims.each_with_index do |e, i|
        next if e == 0
        s = e == 1 ? base[i] : "#{base[i]}^#{e}"
        (e > 0 ? num : den) << s
      end
      unit = (num.empty? ? "1" : num.join("*")) + (den.empty? ? "" : "/" + den.join("*"))
      "%g #{unit}"
    end

    def emit_row(op, arg, sp)
      case op
      when OP_NOP
        ""
      when OP_PUSH
        "  movsd xmm0, [rel cf#{arg}]\n  movsd [rel elo_stack + #{sp*8}], xmm0"
      when OP_PUSH_STR
        "  lea rax, [rel sf#{arg}]\n  mov [rel elo_stack + #{sp*8}], rax"
      when OP_ADD
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm1, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  addsd xmm0, xmm1\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm0"
      when OP_SUB
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm1, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  subsd xmm0, xmm1\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm0"
      when OP_MUL
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm1, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  mulsd xmm0, xmm1\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm0"
      when OP_DIV
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm1, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  divsd xmm0, xmm1\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm0"
      when OP_SQRT
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  sqrtsd xmm0, xmm0\n" +
        "  movsd [rel elo_stack + #{(sp-1)*8}], xmm0"
      when OP_SQ
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  mulsd xmm0, xmm0\n" +
        "  movsd [rel elo_stack + #{(sp-1)*8}], xmm0"
      when OP_NEG
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  movq rax, xmm0\n  btc rax, 63\n  movq xmm0, rax\n" +
        "  movsd [rel elo_stack + #{(sp-1)*8}], xmm0"
      when OP_ABS
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  movq rax, xmm0\n  btr rax, 63\n  movq xmm0, rax\n" +
        "  movsd [rel elo_stack + #{(sp-1)*8}], xmm0"
      when OP_DUP
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  movsd [rel elo_stack + #{sp*8}], xmm0"
      when OP_DROP
        ""
      when OP_SWAP
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm1, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm1\n" +
        "  movsd [rel elo_stack + #{(sp-1)*8}], xmm0"
      when OP_OVER
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd [rel elo_stack + #{sp*8}], xmm0"
      when OP_ROT
        "  movsd xmm0, [rel elo_stack + #{(sp-3)*8}]\n" +
        "  movsd xmm1, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm2, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  movsd [rel elo_stack + #{(sp-3)*8}], xmm1\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm2\n" +
        "  movsd [rel elo_stack + #{(sp-1)*8}], xmm0"
      when OP_TUCK
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm1, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm1\n" +
        "  movsd [rel elo_stack + #{(sp-1)*8}], xmm0\n" +
        "  movsd [rel elo_stack + #{sp*8}], xmm1"
      when OP_LOAD
        "  movsd xmm0, [rel elo_vars + #{arg*8}]\n" +
        "  movsd [rel elo_stack + #{sp*8}], xmm0"
      when OP_STORE
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  movsd [rel elo_vars + #{arg*8}], xmm0"
      when OP_CMP_EQ, OP_CMP_NE, OP_CMP_LT, OP_CMP_LE, OP_CMP_GT, OP_CMP_GE
        setc = {
          OP_CMP_EQ => "sete", OP_CMP_NE => "setne",
          OP_CMP_LT => "setb", OP_CMP_LE => "setbe",
          OP_CMP_GT => "seta", OP_CMP_GE => "setae",
        }[op]
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm1, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  ucomisd xmm0, xmm1\n" +
        "  #{setc} al\n" +
        "  movzx eax, al\n" +
        "  cvtsi2sd xmm0, eax\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm0"
      when OP_GUARD
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  xorpd xmm1, xmm1\n" +
        "  ucomisd xmm0, xmm1\n" +
        "  je #{arg}"
      when OP_LABEL
        "#{arg}:"
      when OP_JMP
        "  jmp #{arg}"
      when OP_PRINT_NUM
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  lea rdi, [rel pf#{arg}]\n" +
        "  call elo_out"
      when OP_PRINT_STR
        "  mov rdi, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  call elo_puts"
      when OP_SIN, OP_COS, OP_TAN, OP_EXP, OP_LN, OP_LOG10
        fn = {
          OP_SIN => "sin", OP_COS => "cos", OP_TAN => "tan",
          OP_EXP => "exp", OP_LN => "log", OP_LOG10 => "log10",
        }[op]
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  call #{c_sym(fn)}#{c_plt}\n" +
        "  movsd [rel elo_stack + #{(sp-1)*8}], xmm0"
      when OP_POW
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm1, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  call #{c_sym('pow')}#{c_plt}\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm0"
      when OP_FMOD
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm1, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  call #{c_sym('fmod')}#{c_plt}\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm0"
      when OP_ADDR_OF
        "  lea rax, [rel elo_vars + #{arg*8}]\n" +
        "  mov [rel elo_stack + #{sp*8}], rax"
      when OP_DEREF
        "  mov rax, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  movsd xmm0, [rax]\n" +
        "  movsd [rel elo_stack + #{(sp-1)*8}], xmm0"
      when OP_STORE_PTR
        "  mov rax, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd [rax], xmm0"
      when OP_PTR_ADD
        "  mov rax, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  cvttsd2si rcx, xmm0\n" +
        "  add rax, rcx\n" +
        "  mov [rel elo_stack + #{(sp-2)*8}], rax"
      when OP_PTR_DIFF
        "  mov rax, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  mov rcx, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  sub rax, rcx\n" +
        "  cvtsi2sd xmm0, rax\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm0"
      when OP_MEM_ALLOC
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  cvttsd2si rdi, xmm0\n" +
        "  call elo_alloc\n" +
        "  mov [rel elo_stack + #{(sp-1)*8}], rax"
      when OP_MEM_FREE
        "  mov rdi, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  call elo_free"
      when OP_BUF_NEW
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  cvttsd2si rdi, xmm0\n" +
        "  shl rdi, 3\n" +
        "  call elo_alloc\n" +
        "  mov [rel elo_stack + #{(sp-1)*8}], rax"
      when OP_BUF_GET
        "  mov rax, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  cvttsd2si rcx, xmm0\n" +
        "  movsd xmm0, [rax + rcx*8]\n" +
        "  movsd [rel elo_stack + #{(sp-2)*8}], xmm0"
      when OP_BUF_SET
        "  mov rax, [rel elo_stack + #{(sp-3)*8}]\n" +
        "  movsd xmm0, [rel elo_stack + #{(sp-2)*8}]\n" +
        "  cvttsd2si rcx, xmm0\n" +
        "  movsd xmm0, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  movsd [rax + rcx*8], xmm0"
      when OP_BUF_FREE
        "  mov rdi, [rel elo_stack + #{(sp-1)*8}]\n" +
        "  call elo_free"
      when OP_SYS_ARG
        "  mov rax, [rel elo_argv]\n" +
        "  test rax, rax\n  jz 1f\n" +
        "  mov rax, [rax + 8]\n  test rax, rax\n  jz 1f\n" +
        "  jmp 2f\n" +
        "1: lea rax, [rel sf_empty]\n" +
        "2: mov [rel elo_stack + #{sp*8}], rax"
      when OP_SYS_FAIL
        "  mov edi, 1\n  mov eax, 60\n  syscall"
      else
        "  ; unknown op #{op.inspect}"
      end
    end

    def emit_nasm
      out = []
      out << "; generated by elo.rb (#{@target})"
      out << "BITS 64"
      out << "default rel"
      out << ""
      out << "section .rodata"
      @cat.consts.each_with_index { |c, i| out << "  cf#{i}: dq #{fmt_f64(c)}" }
      @cat.strings.each_with_index { |s, i| out << "  sf#{i}: db #{s.bytes.join(', ')}, 0" }
      @cat.fmts.each_with_index do |f, i|
        out << "  pf#{i}: db \"#{fmt_str(f[:dims], f[:scale])}\", 10, 0"
      end
      out << "  sfmt: db \"%s\", 10, 0"
      out << "  sf_empty: db 0"           # FIX: emit here, not trailing block
      out << ""
      out << "section .bss"
      out << "  elo_vars:  resq #{[@cat.nvars, 1].max}"
      out << "  elo_stack: resq #{[@cat.peak, 2].max}"
      out << "  elo_argc:  resq 1"
      out << "  elo_argv:  resq 1"
      out << ""
      out << "section .text"
      out << "  global #{c_sym('main')}"
      %w[printf malloc free sin cos tan exp log log10 pow fmod].each do |fn|
        out << "  extern #{c_sym(fn)}"
      end
      out << ""
      out << "elo_out:"
      out << "  push rbp\n  mov rbp, rsp\n  and rsp, -16\n  mov eax, 1\n" +
             "  call #{c_sym('printf')}#{c_plt}\n  mov rsp, rbp\n  pop rbp\n  ret"
      out << ""
      out << "elo_puts:"
      out << "  push rbp\n  mov rbp, rsp\n  and rsp, -16\n  mov rsi, rdi\n" +
             "  lea rdi, [rel sfmt]\n  xor eax, eax\n" +
             "  call #{c_sym('printf')}#{c_plt}\n  mov rsp, rbp\n  pop rbp\n  ret"
      out << ""
      out << "elo_alloc:"
      out << "  push rbp\n  mov rbp, rsp\n  and rsp, -16\n" +
             "  call #{c_sym('malloc')}#{c_plt}\n  mov rsp, rbp\n  pop rbp\n  ret"
      out << ""
      out << "elo_free:"
      out << "  push rbp\n  mov rbp, rsp\n  and rsp, -16\n" +
             "  call #{c_sym('free')}#{c_plt}\n  mov rsp, rbp\n  pop rbp\n  ret"
      out << ""
      out << "#{c_sym('main')}:"
      out << "  push rbp\n  mov rbp, rsp\n  and rsp, -16\n" +
             "  mov [rel elo_argc], edi\n  mov [rel elo_argv], rsi"
      out << ""
      @cat.ni.times do |n|
        s = emit_row(@cat.ir_op[n], @cat.ir_arg[n], @cat.ir_sp[n])
        out << s unless s.empty?
      end
      out << ""
      out << "  xor eax, eax\n  mov rsp, rbp\n  pop rbp\n  ret"
      out.join("\n")
    end
  end

  # ═══════════════════════════════════════════════════════════════════
  # FORMATS — input detection
  # ═══════════════════════════════════════════════════════════════════
  module Formats
    module_function

    def detect(path)
      case path
      when /\.elo$/i then return :elo
      when /\.ir$/i  then return :ir
      when /\.(asm|s)$/i then return :asm
      end
      return :elo unless File.exist?(path)
      head = File.binread(path, 16).to_s
      return :ir  if head.b.start_with?("\x04\x08".b)
      text = (File.read(path, 500) rescue "")
      return :asm if text =~ /\A\s*(;|BITS\b|section\b|default\s+rel)/i
      :elo
    end

    def detect_content(raw)
      return :ir if raw.b.start_with?("\x04\x08".b)
      return :asm if raw =~ /\A\s*(;|BITS\b|section\b|default\s+rel)/i
      :elo
    end
  end

  # ═══════════════════════════════════════════════════════════════════
  # DRIVER — pipeline router
  # ═══════════════════════════════════════════════════════════════════
  module Driver
    module_function

    def detect_target
      if (env = ENV['ELO_TARGET'])
        return env.to_sym if %w[mac linux].include?(env)
      end
      case RbConfig::CONFIG['host_os']
      when /darwin|mac os/i then :mac
      when /linux/i         then :linux
      else                       :linux
      end
    end

    # Multi-stage pipeline: any format → any format
    def pipeline(input, from: nil, to: :run, output: nil, target: nil)
      target ||= detect_target

      # Read input once
      if input == "-"
        raw = $stdin.read
        input_name = "<stdin>"
        from ||= Formats.detect_content(raw)
      else
        raw = nil
        input_name = input
        from ||= Formats.detect(input)
      end

      # ── Input stage ──
      if from == :ir
        raise "cannot read IR from stdin" if input == "-"
        cat = Catalog.new
        cat.ir_load(input)
      else
        src = input == "-" ? raw : File.read(input)
        case from
        when :elo
          cat = Parser.new.parse_source(src, path: input_name)
        when :asm
          # asm → bin/run skips IR
          if %i[bin run].include?(to)
            return assemble_asm(src, output, target, run: to == :run)
          else
            raise "cannot convert asm → #{to}"
          end
        else
          raise "unknown input format: #{from}"
        end
      end

      # ── Output stage ──
      case to
      when :ir
        output ||= (input == "-" ? "out.ir" : input.sub(/\.\w+$/, ".ir"))
        cat.ir_save(output)
        $stderr.puts "wrote IR: #{output} (#{cat.nw} words, #{cat.ni} ops)"
        output
      when :asm
        output ||= (input == "-" ? "out.asm" : input.sub(/\.\w+$/, ".asm"))
        asm = Emitter.new(cat, target: target).emit_nasm
        File.write(output, asm)
        $stderr.puts "wrote ASM: #{output}"
        output
      when :bin
        asm = Emitter.new(cat, target: target).emit_nasm
        bin = assemble_asm(asm, output, target, run: false)
        $stderr.puts "wrote BIN: #{bin}"
        bin
      when :run
        asm = Emitter.new(cat, target: target).emit_nasm
        assemble_asm(asm, nil, target, run: true)
      else
        raise "unknown output format: #{to}"
      end
    end

    # Assemble + link; optionally run
    def assemble_asm(asm_or_path, output, target, run: false)
      using_temp = !(asm_or_path.is_a?(String) &&
                     File.exist?(asm_or_path) &&
                     asm_or_path.end_with?(".asm"))

      if using_temp
        tmpdir = Dir.mktmpdir
        asm_path = File.join(tmpdir, "p.asm")
        File.write(asm_path, asm_or_path)
        obj = File.join(tmpdir, "p.o")
        default_bin = File.join(tmpdir, "p")
      else
        tmpdir = nil
        asm_path = asm_or_path
        obj = asm_path.sub(/\.asm$/, ".o")
        default_bin = asm_path.sub(/\.asm$/, "")
      end

      bin_out = output || default_bin

      fmt = target == :mac ? "macho64" : "elf64"
      _, e, s = Open3.capture3("nasm", "-f", fmt, asm_path, "-o", obj)
      raise "nasm: #{e}" unless s.success?

      if target == :mac
        _, e, s = Open3.capture3("clang", "-arch", "x86_64", "-o", bin_out, obj)
        unless s.success?
          sdk = `xcrun --show-sdk-path 2>/dev/null`.strip
          args = ["ld", "-arch", "x86_64", "-macosx_version_min", "10.14",
                  "-e", "_main", obj, "-o", bin_out, "-lSystem"]
          args += ["-syslibroot", sdk] unless sdk.empty?
          _, e, s = Open3.capture3(*args)
        end
        raise "link (mac): #{e}" unless s.success?
      else
        _, e, s = Open3.capture3("gcc", "-o", bin_out, obj, "-lm")
        unless s.success?
          _, e, s = Open3.capture3("gcc", "-no-pie", "-o", bin_out, obj, "-lm")
        end
        raise "link (linux): #{e}" unless s.success?
      end

      if run
        system(bin_out)
        $?
      else
        bin_out
      end
    end

    # REPL helper — compile + run, return {out:, err:, ok:}
    def run_source(src, target: nil, path: "<repl>")
      target ||= detect_target
      cat = Parser.new.parse_source(src, path: path)
      asm = Emitter.new(cat, target: target).emit_nasm
      Dir.mktmpdir do |dir|
        asm_p = File.join(dir, "p.asm")
        File.write(asm_p, asm)
        bin = assemble_asm(asm, nil, target, run: false)
        out, err, status = Open3.capture3(bin)
        { out: out, err: err, ok: status.success? }
      end
    end

    def run_file(path, target: nil)
      run_source(File.read(path),
                 target: target || detect_target,
                 path: File.expand_path(path))
    end
  end

  # ═══════════════════════════════════════════════════════════════════
  # CLI + REPL
  # ═══════════════════════════════════════════════════════════════════
  def self.run_cli(argv)
    from = nil; to = nil; target = nil; output = nil; args = []
    i = 0
    while i < argv.size
      case argv[i]
      when "-h", "--help"
        puts "usage: elo [cmd|source|file] [input] [flags]"
        puts "  (no args)           # interactive repl"
        puts "  \"SOURCE\"            # eval source string directly"
        puts "  FILE                # elo/ir/asm → bin → execute"
        puts "  run      INPUT      # elo/ir/asm → bin → execute"
        puts "  compile  INPUT      # → .asm"
        puts "  ir       INPUT      # → .ir"
        puts "  bin      INPUT      # → binary"
        puts "  eval     \"SOURCE\"   # eval source string"
        puts "  repl                # interactive"
        puts "flags: --from elo|ir|asm  --to asm|ir|bin|run  --mac/--linux  -o FILE  -"
        exit 0
      when "--mac"   then target = :mac
      when "--linux" then target = :linux
      when "--from"  then i += 1; from = argv[i].to_sym
      when "--to"    then i += 1; to = argv[i].to_sym
      when "-o"      then i += 1; output = argv[i]
      else args << argv[i]
      end
      i += 1
    end

    if args.empty?
      repl(target: target || Driver.detect_target)
      return
    end

    cmd = args[0]
    input = args[1]

    to ||= case cmd
           when "run"      then :run
           when "compile"  then :asm
           when "ir"       then :ir
           when "bin"      then :bin
           when "assemble" then :bin
           else nil
           end

    begin
      case cmd
      when "eval"
        raise "missing source" unless input
        r = Driver.run_source(input, target: target || Driver.detect_target)
        print r[:out]
        $stderr.print r[:err]
        exit(r[:ok] ? 0 : 1)
      when "repl"
        repl(target: target || Driver.detect_target)
      else
        if to
          src_input = %w[run compile ir bin assemble].include?(cmd) ? (input || "-") : (cmd || "-")
          Driver.pipeline(src_input, from: from, to: to,
                          output: output, target: target || Driver.detect_target)
        elsif cmd == "-" || File.exist?(cmd)
          Driver.pipeline(cmd, from: from, to: :run,
                          output: output, target: target || Driver.detect_target)
        else
          r = Driver.run_source(args.join(" "), target: target || Driver.detect_target)
          print r[:out]
          $stderr.print r[:err]
          exit(r[:ok] ? 0 : 1)
        end
      end
    rescue => e
      warn "error: #{e.message}"
      exit 1
    end
  end

  def self.repl(target: :linux)
    puts "Elo REPL (#{target}) — 'exit' to quit"
    lines = []; last_out = ""
    loop do
      print "> "; $stdout.flush
      line = $stdin.gets or break
      line = line.chomp
      break if %w[exit quit].include?(line)
      next if line.strip.empty?
      buffer = (lines + [line]).join("\n")
      begin
        r = Driver.run_source(buffer, target: target)
        if r[:ok]
          out = r[:out]
          if out.start_with?(last_out)
            print out[last_out.size..] || ""
          else
            print out
          end
          last_out = out
          lines << line
        else
          warn "runtime: #{r[:err]}"
        end
      rescue => e
        warn "error: #{e.message}"
      end
    end
  end
end

Elo.run_cli(ARGV) if __FILE__ == $0
