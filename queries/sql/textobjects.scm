(statement (select (select_expression) @block.inner)) @block.outer
(select_expression (term) @parameter.inner @parameter.outer)
(where predicate: (_) @conditional.inner) @conditional.outer
