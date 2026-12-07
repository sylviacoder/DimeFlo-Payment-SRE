-- Dev/test data only. 20 accounts with GBP 10,000.00 each. Names are made up.
INSERT INTO accounts (account_number, holder_name, balance_pence)
SELECT 'DF-' || lpad(n::text, 8, '0'), name, 1000000
FROM unnest(ARRAY[
  'Amelia Hartley',   'Oliver Pennington', 'Priya Chauhan',    'Callum MacLeod',
  'Siobhan Gallagher','Tomasz Nowicki',    'Grace Okafor',     'Rhys Llewellyn',
  'Hannah Whitfield', 'Imran Siddiqui',    'Eleanor Ashworth', 'Kwame Mensah',
  'Isla Fraser',      'Daniel Brennan',    'Fatima Begum',     'George Thornton',
  'Megan Pryce',      'Arjun Patel',       'Chloe Kavanagh',   'Samuel Adeyemi'
]) WITH ORDINALITY AS t(name, n)
ON CONFLICT (account_number) DO NOTHING;
