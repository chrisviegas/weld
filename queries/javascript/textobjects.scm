(function_declaration body: (_) @function.inner) @function.outer
(function_expression body: (_) @function.inner) @function.outer
(generator_function_declaration body: (_) @function.inner) @function.outer
(generator_function body: (_) @function.inner) @function.outer
(method_definition body: (_) @function.inner) @function.outer
(arrow_function body: (_) @function.inner) @function.outer
(class_declaration body: (_) @class.inner) @class.outer
(class body: (_) @class.inner) @class.outer
(formal_parameters (_) @parameter.inner @parameter.outer)
(arrow_function parameter: (_) @parameter.inner @parameter.outer)
(arguments (_) @parameter.inner @parameter.outer)
(if_statement consequence: (_) @conditional.inner) @conditional.outer
(for_statement body: (_) @loop.inner) @loop.outer
(for_in_statement body: (_) @loop.inner) @loop.outer
(while_statement body: (_) @loop.inner) @loop.outer
(do_statement body: (_) @loop.inner) @loop.outer
(try_statement body: (_) @block.inner) @block.outer
(function_declaration body: (statement_block) @block.outer @block.inner)
(method_definition body: (statement_block) @block.outer @block.inner)
(arrow_function body: (statement_block) @block.outer @block.inner)
