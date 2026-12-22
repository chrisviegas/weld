(function_definition body: (_) @function.inner) @function.outer
(struct_specifier body: (_) @class.inner) @class.outer
(union_specifier body: (_) @class.inner) @class.outer
(enum_specifier body: (_) @class.inner) @class.outer
(parameter_list (_) @parameter.inner @parameter.outer)
(argument_list (_) @parameter.inner @parameter.outer)
(if_statement consequence: (_) @conditional.inner) @conditional.outer
(for_statement body: (_) @loop.inner) @loop.outer
(while_statement body: (_) @loop.inner) @loop.outer
(do_statement body: (_) @loop.inner) @loop.outer
(function_definition body: (compound_statement) @block.outer @block.inner)
