export interface BankAccountDetails {
  bankName: string;
  accountName: string;
  accountNumber: string;
  swiftCode?: string;
}

export const COMPANY_BANK_ACCOUNTS: BankAccountDetails[] = [
  {
    bankName: 'Access Bank',
    accountName: 'Afrique Con Limited',
    accountNumber: '1982115542',
  },
  {
    bankName: 'Fidelity Bank',
    accountName: 'Afrique Con Limited',
    accountNumber: '5080187969',
  },
];
