// Loaded before every test file (`npm test`). Pins the terminal hosts to cmux, whose tests
// use a stand-in binary: herdr may be installed and running on the machine running the
// tests, and its real panes must never leak into a test. A test about herdr sets its own.
// Assigned, not `??=`: the README suggests exporting GUILDHALL_TERMINALS, and anyone who had
// would have run the whole suite against their real herdr.
process.env.GUILDHALL_TERMINALS = 'cmux'
