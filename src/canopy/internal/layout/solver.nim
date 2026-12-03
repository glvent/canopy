## Add-only Cassowary tableau, ported from Kasuari 0.4.12 (MIT).
## This is the solver subset used by Ratatui layout: required/weighted
## equalities and inequalities, artificial feasibility, and simplex pivots.
import std/tables

type
  Relation* {.pure.} = enum Equal, LessOrEqual, GreaterOrEqual
  Term* = tuple[variable: int, coefficient: float64]
  Expression* = object
    terms*: seq[Term]
    constant*: float64
  # Symbol 0 is Invalid and doubles as the "no symbol" result of the search helpers below.
  SymbolKind = enum Invalid, External, Slack, Error, Dummy
  Cell = tuple[symbol: int, value: float64]
  Row = object
    ## Tableau row: a constant plus weighted symbols, kept solved for one basic variable. Cells
    ## keep insertion order, which decides pivot ties, so removal is always ordered.
    cells: seq[Cell]
    constant: float64
  Solver* = object
    ## `rows[i]` is solved for the basic symbol `basic[i]`, in insertion order; `rowOf` maps a
    ## symbol to its row index, or -1 when it is not basic. `slots` is scratch for `merge`, -1
    ## for every symbol between calls.
    symbols: seq[SymbolKind]
    variables: Table[int, int]
    basic: seq[int]
    rows: seq[Row]
    rowOf: seq[int]
    slots: seq[int]
    objective: Row
    artificial: Row
    hasArtificial: bool
  SolverError* = object of CatchableError

const Required* = 1_001_001_000.0 ## Strength at or above which a constraint must hold exactly.

# Kasuari's epsilon; smaller coefficients are dropped so the tableau stays sparse and stable.

func nearZero(value: float64): bool = abs(value) < 1e-8
func variable*(id: int): Expression = Expression(terms: @[(id, 1.0)])
func constant*(value: float64): Expression = Expression(constant: value)
func `*`*(expression: Expression, factor: float64): Expression =
  result.constant = expression.constant * factor
  for term in expression.terms:
    result.terms.add (term.variable, term.coefficient * factor)

func `/`*(expression: Expression, divisor: float64): Expression =
  result.constant = expression.constant / divisor
  for term in expression.terms:
    result.terms.add (term.variable, term.coefficient / divisor)

func `-`*(left, right: Expression): Expression =
  result = left
  result.constant -= right.constant
  for term in right.terms: result.terms.add (term.variable, -term.coefficient)

func `-`*(left: Expression, right: float64): Expression = left - constant(right)

proc initSolver*(): Solver = Solver(symbols: @[Invalid], rowOf: @[-1], slots: @[-1])
proc newSymbol(solver: var Solver, kind: SymbolKind): int =
  result = solver.symbols.len
  solver.symbols.add kind
  solver.rowOf.add -1
  solver.slots.add -1

proc variableSymbol(solver: var Solver, variable: int): int =
  result = solver.variables.getOrDefault(variable)
  if result == 0:
    result = solver.newSymbol(External)
    solver.variables[variable] = result

proc addRow(solver: var Solver, symbol: int, row: sink Row) =
  ## Appends `row` as the row solved for `symbol`, which must not already be basic.
  assert solver.rowOf[symbol] < 0
  solver.rowOf[symbol] = solver.rows.len
  solver.basic.add symbol
  solver.rows.add row

proc removeRow(solver: var Solver, index: int): Row =
  result = move(solver.rows[index])
  solver.rowOf[solver.basic[index]] = -1
  solver.rows.delete(index)
  solver.basic.delete(index)
  for i in index..<solver.basic.len: solver.rowOf[solver.basic[i]] = i

func find(row: Row, symbol: int): int =
  for i, cell in row.cells:
    if cell.symbol == symbol: return i
  -1

func coefficient(row: Row, symbol: int): float64 =
  let i = row.find(symbol)
  if i >= 0: row.cells[i].value else: 0.0

proc remove(row: var Row, symbol: int) =
  let i = row.find(symbol)
  if i >= 0: row.cells.delete(i)

proc insert(row: var Row, symbol: int, value: float64) =
  ## Adds `value` to the symbol's coefficient: updates in place, appends a new symbol, and drops
  ## one whose sum is near zero.
  let i = row.find(symbol)
  if i < 0:
    if not nearZero(value): row.cells.add (symbol, value)
  else:
    let sum = row.cells[i].value + value
    if nearZero(sum): row.cells.delete(i)
    else: row.cells[i].value = sum

proc merge(row: var Row, other: Row, coefficient: float64, slots: var seq[int]) =
  ## Adds `other` times `coefficient` in one pass over the row, with the same result as inserting
  ## each of its cells in turn: matched cells update in place and drop when their sum is near
  ## zero, then unmatched cells append in `other`'s order. A cell whose symbol is negated is
  ## dropped too. `slots` maps each symbol of `other` to its cell while merging.
  row.constant += other.constant * coefficient
  for j, cell in other.cells: slots[cell.symbol] = j
  var kept = 0
  for i in 0..<row.cells.len:
    var cell = row.cells[i]
    if cell.symbol < 0: continue
    let j = slots[cell.symbol]
    if j >= 0:
      slots[cell.symbol] = -1
      # Separate statements keep the C compiler from fusing a multiply-add, which would round
      # differently from inserting the product.
      let value = other.cells[j].value * coefficient
      let sum = cell.value + value
      if nearZero(sum): continue
      cell.value = sum
    row.cells[kept] = cell
    inc kept
  row.cells.setLen(kept)
  for cell in other.cells:
    if slots[cell.symbol] >= 0:
      slots[cell.symbol] = -1
      let value = cell.value * coefficient
      if not nearZero(value): row.cells.add (cell.symbol, value)

proc reverse(row: var Row) =
  row.constant = -row.constant
  for cell in row.cells.mitems: cell.value = -cell.value

proc solve(row: var Row, symbol: int) =
  let i = row.find(symbol)
  let factor = -1.0 / row.cells[i].value
  row.cells.delete(i)
  row.constant *= factor
  for cell in row.cells.mitems: cell.value *= factor

proc solve(row: var Row, left, right: int) =
  row.insert(left, -1.0)
  row.solve(right)

proc substitute(row: var Row, symbol: int, other: Row, slots: var seq[int]) =
  let i = row.find(symbol)
  if i >= 0:
    let coefficient = row.cells[i].value
    row.cells[i].symbol = -symbol
    row.merge(other, coefficient, slots)

proc substitute(solver: var Solver, symbol: int, row: Row) =
  for other in solver.rows.mitems: other.substitute(symbol, row, solver.slots)
  solver.objective.substitute(symbol, row, solver.slots)
  if solver.hasArtificial: solver.artificial.substitute(symbol, row, solver.slots)

# Returns the first symbol that can still improve the objective, or 0 when it is optimal.

proc entering(solver: Solver, row: Row): int =
  for cell in row.cells:
    if solver.symbols[cell.symbol] != Dummy and cell.value < 0.0: return cell.symbol

# Simplex loop; External symbols are never chosen as leaving rows because they must stay basic.

proc optimize(solver: var Solver, artificial = false) =
  while true:
    let entry = if artificial: solver.entering(solver.artificial)
                else: solver.entering(solver.objective)
    if entry == 0: return
    var ratio = Inf
    var leaving = -1
    for i, row in solver.rows:
      if solver.symbols[solver.basic[i]] != External:
        let coefficient = row.coefficient(entry)
        if coefficient < 0.0:
          let candidate = -row.constant / coefficient
          if candidate < ratio:
            ratio = candidate
            leaving = i
    if leaving < 0: raise newException(SolverError, "Cassowary objective is unbounded")
    let symbol = solver.basic[leaving]
    var row = solver.removeRow(leaving)
    row.solve(symbol, entry)
    solver.substitute(entry, row)
    solver.addRow(entry, move(row))

# Phase-one feasibility: minimize an artificial variable, then drop it from the tableau.
# False means the required constraint cannot be satisfied.

proc artificial(solver: var Solver, source: sink Row): bool =
  let art = solver.newSymbol(Slack)
  solver.artificial = source
  solver.addRow(art, source)
  solver.hasArtificial = true
  solver.optimize(true)
  result = nearZero(solver.artificial.constant)
  solver.hasArtificial = false
  let index = solver.rowOf[art]
  if index >= 0:
    var row = solver.removeRow(index)
    if row.cells.len == 0: return
    var entry = 0
    for cell in row.cells:
      if solver.symbols[cell.symbol] in {Slack, Error}:
        entry = cell.symbol
        break
    if entry == 0: return false
    row.solve(art, entry)
    solver.substitute(entry, row)
    solver.addRow(entry, move(row))
  for row in solver.rows.mitems: row.remove(art)
  solver.objective.remove(art)

proc addConstraint*(solver: var Solver, expression: Expression,
                    relation: Relation, strength = Required) =
  ## Adds a constraint and re-optimizes; required rows use artificial variables when they are
  ## infeasible at insert time.
  var row = Row(constant: expression.constant)
  for term in expression.terms:
    if not nearZero(term.coefficient):
      let symbol = solver.variableSymbol(term.variable)
      let index = solver.rowOf[symbol]
      if index >= 0: row.merge(solver.rows[index], term.coefficient, solver.slots)
      else: row.insert(symbol, term.coefficient)
  var marker, other: int
  if relation != Relation.Equal:
    let coefficient = if relation == Relation.LessOrEqual: 1.0 else: -1.0
    marker = solver.newSymbol(Slack)
    row.insert(marker, coefficient)
    if strength < Required:
      other = solver.newSymbol(Error)
      row.insert(other, -coefficient)
      solver.objective.insert(other, strength)
  elif strength < Required:
    marker = solver.newSymbol(Error)
    other = solver.newSymbol(Error)
    row.insert(marker, -1.0)
    row.insert(other, 1.0)
    solver.objective.insert(marker, strength)
    solver.objective.insert(other, strength)
  else:
    marker = solver.newSymbol(Dummy)
    row.insert(marker, 1.0)
  # The simplex invariant requires a nonnegative constant.
  if row.constant < 0.0: row.reverse()
  var subject = 0
  for cell in row.cells:
    if solver.symbols[cell.symbol] == External:
      subject = cell.symbol
      break
  if subject == 0:
    if solver.symbols[marker] in {Slack, Error} and row.coefficient(marker) < 0.0:
      subject = marker
    elif solver.symbols[other] in {Slack, Error} and row.coefficient(other) < 0.0:
      subject = other
  if subject == 0:
    var allDummies = true
    for cell in row.cells:
      if solver.symbols[cell.symbol] != Dummy: allDummies = false
    if allDummies:
      if not nearZero(row.constant):
        raise newException(SolverError, "Unsatisfiable required constraint")
      subject = marker
  if subject == 0:
    # No external variable to pivot on; try artificial feasibility before rejecting.
    if not solver.artificial(move(row)):
      raise newException(SolverError, "Unsatisfiable required constraint")
  else:
    row.solve(subject)
    solver.substitute(subject, row)
    solver.addRow(subject, move(row))
  solver.optimize()

proc value*(solver: Solver, variable: int): float64 =
  let symbol = solver.variables.getOrDefault(variable)
  let index = solver.rowOf[symbol]
  if index >= 0: solver.rows[index].constant else: 0.0
