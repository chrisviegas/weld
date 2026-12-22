(function_definition body: (block) @function.inner) @function.outer
(lambda body: (_) @function.inner) @function.outer
(class_definition body: (block) @class.inner) @class.outer
(parameters (_) @parameter.inner @parameter.outer)
(argument_list (_) @parameter.inner @parameter.outer)
(if_statement consequence: (block) @conditional.inner) @conditional.outer
(for_statement body: (block) @loop.inner) @loop.outer
(while_statement body: (block) @loop.inner) @loop.outer
(with_statement body: (block) @block.inner) @block.outer
(try_statement body: (block) @block.inner) @block.outer
