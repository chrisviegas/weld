(function_definition body: (_) @function.inner) @function.outer
(command argument: (_) @parameter.inner @parameter.outer)
(if_statement "then" (_) @conditional.inner) @conditional.outer
(for_statement body: (_) @loop.inner) @loop.outer
(while_statement body: (_) @loop.inner) @loop.outer
(function_definition body: (compound_statement) @block.outer @block.inner)
