(function_declaration body: (block) @function.inner) @function.outer
(method_declaration body: (block) @function.inner) @function.outer
(func_literal body: (block) @function.inner) @function.outer
(type_declaration (type_spec type: (_) @class.inner)) @class.outer
(parameter_list (_) @parameter.inner @parameter.outer)
(argument_list (_) @parameter.inner @parameter.outer)
(if_statement consequence: (block) @conditional.inner) @conditional.outer
(for_statement body: (block) @loop.inner) @loop.outer
(function_declaration body: (block) @block.outer @block.inner)
(method_declaration body: (block) @block.outer @block.inner)
