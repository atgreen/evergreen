# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""The syntax tree node classes of CPython 3.14's ast module, for egpy.

This module has the classes only. egpy does not build these trees from
source: compile(..., PyCF_ONLY_AST), and so ast.parse, is not supported."""

PyCF_ALLOW_TOP_LEVEL_AWAIT = 8192
PyCF_ONLY_AST = 1024
PyCF_OPTIMIZED_AST = 33792
PyCF_TYPE_COMMENTS = 4096


class AST:
    _fields = ()
    _attributes = ()
    _lists = ()
    _optional = ()
    __match_args__ = ()

    def __init__(self, *args, **kwargs):
        fields = self._fields
        if len(args) > len(fields):
            raise TypeError(f"{type(self).__name__} constructor takes at most "
                            f"{len(fields)} positional argument{'' if len(fields) == 1 else 's'}")
        for name, value in zip(fields, args):
            setattr(self, name, value)
        for name, value in kwargs.items():
            if name in fields[:len(args)]:
                raise TypeError(f"{type(self).__name__} got multiple values for argument {name!r}")
            setattr(self, name, value)
        # A list field starts empty and an optional one is None.
        for name in self._lists:
            if name not in self.__dict__:
                setattr(self, name, [])
        for name in self._optional:
            if name not in self.__dict__:
                setattr(self, name, None)

    def __reduce__(self):
        return type(self), (), dict(self.__dict__)

    def __replace__(self, **kwargs):
        values = dict(self.__dict__)
        values.update(kwargs)
        return type(self)(**values)


AST.__module__ = "ast"

# One line for each class: its name, its base, its fields and its
# attributes. A field marked * holds a list and one marked ? may be
# None. "-" means the class adds none of its own and "=" means none at all.
_NODES = """
mod AST = =
Module mod body*,type_ignores* -
Interactive mod body* -
Expression mod body -
FunctionType mod argtypes*,returns -
stmt AST = lineno,col_offset,end_lineno,end_col_offset
FunctionDef stmt name,args,body*,decorator_list*,returns?,type_comment?,type_params* -
AsyncFunctionDef stmt name,args,body*,decorator_list*,returns?,type_comment?,type_params* -
ClassDef stmt name,bases*,keywords*,body*,decorator_list*,type_params* -
Return stmt value? -
Delete stmt targets* -
Assign stmt targets*,value,type_comment? -
TypeAlias stmt name,type_params*,value -
AugAssign stmt target,op,value -
AnnAssign stmt target,annotation,value?,simple -
For stmt target,iter,body*,orelse*,type_comment? -
AsyncFor stmt target,iter,body*,orelse*,type_comment? -
While stmt test,body*,orelse* -
If stmt test,body*,orelse* -
With stmt items*,body*,type_comment? -
AsyncWith stmt items*,body*,type_comment? -
Match stmt subject,cases* -
Raise stmt exc?,cause? -
Try stmt body*,handlers*,orelse*,finalbody* -
TryStar stmt body*,handlers*,orelse*,finalbody* -
Assert stmt test,msg? -
Import stmt names* -
ImportFrom stmt module?,names*,level? -
Global stmt names* -
Nonlocal stmt names* -
Expr stmt value -
Pass stmt = -
Break stmt = -
Continue stmt = -
expr AST = lineno,col_offset,end_lineno,end_col_offset
BoolOp expr op,values* -
NamedExpr expr target,value -
BinOp expr left,op,right -
UnaryOp expr op,operand -
Lambda expr args,body -
IfExp expr test,body,orelse -
Dict expr keys*,values* -
Set expr elts* -
ListComp expr elt,generators* -
SetComp expr elt,generators* -
DictComp expr key,value,generators* -
GeneratorExp expr elt,generators* -
Await expr value -
Yield expr value? -
YieldFrom expr value -
Compare expr left,ops*,comparators* -
Call expr func,args*,keywords* -
FormattedValue expr value,conversion,format_spec? -
Interpolation expr value,str,conversion,format_spec? -
JoinedStr expr values* -
TemplateStr expr values* -
Constant expr value,kind? -
Attribute expr value,attr,ctx -
Subscript expr value,slice,ctx -
Starred expr value,ctx -
Name expr id,ctx -
List expr elts*,ctx -
Tuple expr elts*,ctx -
Slice expr lower?,upper?,step? -
expr_context AST = =
Load expr_context = -
Store expr_context = -
Del expr_context = -
boolop AST = =
And boolop = -
Or boolop = -
operator AST = =
Add operator = -
Sub operator = -
Mult operator = -
MatMult operator = -
Div operator = -
Mod operator = -
Pow operator = -
LShift operator = -
RShift operator = -
BitOr operator = -
BitXor operator = -
BitAnd operator = -
FloorDiv operator = -
unaryop AST = =
Invert unaryop = -
Not unaryop = -
UAdd unaryop = -
USub unaryop = -
cmpop AST = =
Eq cmpop = -
NotEq cmpop = -
Lt cmpop = -
LtE cmpop = -
Gt cmpop = -
GtE cmpop = -
Is cmpop = -
IsNot cmpop = -
In cmpop = -
NotIn cmpop = -
comprehension AST target,iter,ifs*,is_async =
excepthandler AST = lineno,col_offset,end_lineno,end_col_offset
ExceptHandler excepthandler type?,name?,body* -
arguments AST posonlyargs*,args*,vararg?,kwonlyargs*,kw_defaults*,kwarg?,defaults* =
arg AST arg,annotation?,type_comment? lineno,col_offset,end_lineno,end_col_offset
keyword AST arg?,value lineno,col_offset,end_lineno,end_col_offset
alias AST name,asname? lineno,col_offset,end_lineno,end_col_offset
withitem AST context_expr,optional_vars? =
match_case AST pattern,guard?,body* =
pattern AST = lineno,col_offset,end_lineno,end_col_offset
MatchValue pattern value -
MatchSingleton pattern value -
MatchSequence pattern patterns* -
MatchMapping pattern keys*,patterns*,rest? -
MatchClass pattern cls,patterns*,kwd_attrs*,kwd_patterns* -
MatchStar pattern name? -
MatchAs pattern pattern?,name? -
MatchOr pattern patterns* -
type_ignore AST = =
TypeIgnore type_ignore lineno,tag -
type_param AST = lineno,col_offset,end_lineno,end_col_offset
TypeVar type_param name,bound?,default_value? -
ParamSpec type_param name,default_value? -
TypeVarTuple type_param name,default_value? -
"""


def _define():
    namespace = globals()
    for line in _NODES.strip().splitlines():
        name, base, fields, attributes = line.split()
        body = {"__module__": "ast"}
        if fields != "-":
            names = [] if fields == "=" else fields.split(",")
            plain = tuple(f.rstrip("*?") for f in names)
            body["_fields"] = plain
            body["__match_args__"] = plain
            body["_lists"] = tuple(f[:-1] for f in names if f.endswith("*"))
            body["_optional"] = tuple(f[:-1] for f in names if f.endswith("?"))
        if attributes != "-":
            body["_attributes"] = () if attributes == "=" else tuple(attributes.split(","))
        namespace[name] = type(name, (namespace[base],), body)


_define()
del _define
