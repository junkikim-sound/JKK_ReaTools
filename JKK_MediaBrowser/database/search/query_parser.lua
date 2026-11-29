-- @noindex
--[[
JKK Media Browser
Module: database/search/query_parser.lua
version: 1.0.0

Parses the Media Browser Boolean search expression into an AST.

Grammar / precedence:
  expression := or_expression
  or_expression := and_expression (OR and_expression)*
  and_expression := unary_expression ((AND)? unary_expression)*
  unary_expression := (NOT | "-") unary_expression | primary
  primary := TERM | PHRASE | "(" expression ")"

Whitespace means implicit AND. Explicit AND is also accepted. OR has lower
precedence than AND. Unary NOT has the highest precedence. Parentheses are an
additional convenience beyond the minimum v2.1 syntax.

Public API:
  local ast, err = Parser.parse('metal impact -reverb')
  local tokens, err = Parser.tokenize('metal OR "heavy impact"')
]]

local M = {}
M.VERSION = "0.1.0"

local function normalize(value)
  local text = tostring(value or "")
  text = text:gsub("%s+", " ")
  text = text:gsub("^%s+", ""):gsub("%s+$", "")
  return string.lower(text)
end
M.normalize = normalize

local function tokenize(query)
  if type(query) ~= "string" then
    return nil, "Search query must be a string"
  end

  local tokens = {}
  local i = 1
  local length = #query

  while i <= length do
    local ch = query:sub(i, i)

    if ch:match("%s") then
      i = i + 1

    elseif ch == "(" then
      tokens[#tokens + 1] = { type = "LPAREN", value = ch }
      i = i + 1

    elseif ch == ")" then
      tokens[#tokens + 1] = { type = "RPAREN", value = ch }
      i = i + 1

    elseif ch == "-" then
      -- A leading hyphen denotes NOT. A hyphen inside a word remains part
      -- of that term (e.g. sci-fi). `-"two words"` is supported as well.
      local previous = i > 1 and query:sub(i - 1, i - 1) or ""
      if previous == "" or previous:match("%s") or previous == "(" then
        tokens[#tokens + 1] = { type = "NOT", value = "-" }
        i = i + 1
      else
        local start = i
        i = i + 1
        while i <= length do
          local c = query:sub(i, i)
          if c:match("%s") or c == "(" or c == ")" then break end
          i = i + 1
        end
        tokens[#tokens + 1] = { type = "TERM", value = query:sub(start, i - 1), phrase = false }
      end

    elseif ch == '"' or ch == "'" then
      local quote = ch
      i = i + 1
      local buffer = {}
      local closed = false
      while i <= length do
        local c = query:sub(i, i)
        if c == "\\" and i < length then
          local next_char = query:sub(i + 1, i + 1)
          if next_char == quote or next_char == "\\" then
            buffer[#buffer + 1] = next_char
            i = i + 2
          else
            buffer[#buffer + 1] = c
            i = i + 1
          end
        elseif c == quote then
          closed = true
          i = i + 1
          break
        else
          buffer[#buffer + 1] = c
          i = i + 1
        end
      end

      if not closed then return nil, "Unterminated quoted phrase" end
      local value = normalize(table.concat(buffer))
      if value == "" then return nil, "Empty quoted phrases are not searchable" end
      tokens[#tokens + 1] = { type = "PHRASE", value = value, phrase = true }

    else
      local start = i
      while i <= length do
        local c = query:sub(i, i)
        if c:match("%s") or c == "(" or c == ")" or c == '"' or c == "'" then break end
        i = i + 1
      end

      -- Defensive progress in case a non-ASCII byte or unusual punctuation
      -- reached this branch without advancing.
      if i == start then i = i + 1 end
      local value = query:sub(start, i - 1)
      local upper = string.upper(value)
      if upper == "OR" then
        tokens[#tokens + 1] = { type = "OR", value = value }
      elseif upper == "AND" then
        tokens[#tokens + 1] = { type = "AND", value = value }
      elseif upper == "NOT" then
        tokens[#tokens + 1] = { type = "NOT", value = value }
      else
        tokens[#tokens + 1] = { type = "TERM", value = normalize(value), phrase = false }
      end
    end
  end

  return tokens
end

M.tokenize = tokenize

function M.parse(query)
  local tokens, token_error = tokenize(query)
  if not tokens then return nil, token_error end

  if #tokens == 0 then
    return { type = "all", empty = true, source = query }
  end

  local position = 1
  local function peek()
    return tokens[position]
  end
  local function consume(expected)
    local token = tokens[position]
    if token and (not expected or token.type == expected) then
      position = position + 1
      return token
    end
    return nil
  end

  local parse_or_expression

  local function parse_primary()
    local token = peek()
    if not token then return nil, "Expected a search term" end

    if token.type == "TERM" or token.type == "PHRASE" then
      consume()
      return {
        type = "term",
        value = token.value,
        phrase = token.type == "PHRASE",
      }

    elseif token.type == "LPAREN" then
      consume("LPAREN")
      if peek() and peek().type == "RPAREN" then
        return nil, "Empty parentheses are not allowed"
      end
      local expression, parse_error = parse_or_expression()
      if not expression then return nil, parse_error end
      if not consume("RPAREN") then
        return nil, "Missing closing parenthesis"
      end
      return expression
    end

    return nil, "Expected a search term or parenthesized expression, got " .. token.type
  end

  local function parse_unary()
    local token = peek()
    if token and token.type == "NOT" then
      consume("NOT")
      if not peek() then return nil, "NOT operator has no following term" end
      local child, parse_error = parse_unary()
      if not child then return nil, parse_error end
      return { type = "not", child = child }
    end
    return parse_primary()
  end

  local function begins_unary(token)
    return token and (token.type == "TERM" or token.type == "PHRASE"
      or token.type == "LPAREN" or token.type == "NOT")
  end

  local function parse_and_expression()
    local left, parse_error = parse_unary()
    if not left then return nil, parse_error end

    while true do
      local token = peek()
      if not token then break end
      if token.type == "OR" or token.type == "RPAREN" then break end

      if token.type == "AND" then
        consume("AND")
        if not begins_unary(peek()) then
          return nil, "AND operator has no right-hand term"
        end
      elseif not begins_unary(token) then
        return nil, "Unexpected token " .. tostring(token.type)
      end

      local right, right_error = parse_unary()
      if not right then return nil, right_error end
      left = { type = "and", left = left, right = right }
    end

    return left
  end

  parse_or_expression = function()
    local left, parse_error = parse_and_expression()
    if not left then return nil, parse_error end

    while peek() and peek().type == "OR" do
      consume("OR")
      if not begins_unary(peek()) then
        return nil, "OR operator has no right-hand expression"
      end
      local right, right_error = parse_and_expression()
      if not right then return nil, right_error end
      left = { type = "or", left = left, right = right }
    end

    return left
  end

  local ast, parse_error = parse_or_expression()
  if not ast then return nil, parse_error end

  if position <= #tokens then
    return nil, "Unexpected token " .. tostring(tokens[position].type)
  end

  ast.source = query
  return ast
end

return M
