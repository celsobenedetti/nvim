module.exports = grammar({
  name: 'zdiff',

  extras: $ => [/\n/],

  rules: {
    source: $ => repeat($._item),

    _item: $ => choice($.file, $.line),

    file: $ => prec.right(seq($.file_header, repeat(choice($.hunk, $.line)))),

    hunk: $ => prec.right(seq($.hunk_header, repeat($.line))),

    file_header: $ => token(prec(2, /[ACDMRTUXB?]  .+  \+\d+ -\d+/)),

    hunk_header: $ => token(prec(2, /@@ -\d+(,\d+)? \+\d+(,\d+)? @@.*/)),

    line: $ => token(prec(-1, /[^\n]+/)),
  },
});
