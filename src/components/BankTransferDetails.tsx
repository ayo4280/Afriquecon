import { useTranslation } from 'react-i18next';
import { COMPANY_BANK_ACCOUNTS } from '../config/bankAccount';
import { Landmark } from 'lucide-react';

interface BankTransferDetailsProps {
  amountFcfa: number;
  reference: string;
}

export default function BankTransferDetails({ amountFcfa, reference }: BankTransferDetailsProps) {
  const { t } = useTranslation();

  return (
    <div className="text-left bg-slate-50 border border-slate-200 rounded-2xl p-5">
      <div className="flex items-center gap-2 mb-3">
        <Landmark className="w-5 h-5 text-amber-500" />
        <h3 className="font-bold text-slate-900">{t('bankTransfer.title')}</h3>
      </div>
      <p className="text-sm text-slate-600 mb-4">{t('bankTransfer.instructions')}</p>

      <div className="space-y-3 mb-4">
        {COMPANY_BANK_ACCOUNTS.map((account) => (
          <div key={account.accountNumber} className="space-y-1.5">
            {COMPANY_BANK_ACCOUNTS.length > 1 && (
              <p className="text-xs font-bold uppercase tracking-wider text-amber-600">{account.bankName}</p>
            )}
            <div className="flex justify-between text-sm bg-white rounded-xl px-4 py-2.5 border border-slate-100">
              <span className="text-slate-500">{t('bankTransfer.bankNameLabel')}</span>
              <span className="font-mono font-semibold text-slate-900">{account.bankName}</span>
            </div>
            <div className="flex justify-between text-sm bg-white rounded-xl px-4 py-2.5 border border-slate-100">
              <span className="text-slate-500">{t('bankTransfer.accountNameLabel')}</span>
              <span className="font-mono font-semibold text-slate-900">{account.accountName}</span>
            </div>
            <div className="flex justify-between text-sm bg-white rounded-xl px-4 py-2.5 border border-slate-100">
              <span className="text-slate-500">{t('bankTransfer.accountNumberLabel')}</span>
              <span className="font-mono font-semibold text-slate-900">{account.accountNumber}</span>
            </div>
            {account.swiftCode && (
              <div className="flex justify-between text-sm bg-white rounded-xl px-4 py-2.5 border border-slate-100">
                <span className="text-slate-500">{t('bankTransfer.swiftLabel')}</span>
                <span className="font-mono font-semibold text-slate-900">{account.swiftCode}</span>
              </div>
            )}
          </div>
        ))}
      </div>

      <div className="flex justify-between text-sm bg-white rounded-xl px-4 py-2.5 border border-slate-100 mb-2">
        <span className="text-slate-500">{t('bankTransfer.amountLabel')}</span>
        <span className="text-right">
          <span className="block font-bold text-slate-900">{amountFcfa.toLocaleString()} FCFA</span>
          <span className="block text-xs font-semibold text-slate-500">≈ ₦{(amountFcfa * 2.5).toLocaleString()}</span>
        </span>
      </div>
      <div className="flex justify-between items-center text-sm bg-amber-50 rounded-xl px-4 py-2.5 border border-amber-200">
        <span className="text-amber-800 font-medium">{t('bankTransfer.referenceLabel')}</span>
        <span className="font-mono font-extrabold text-amber-900">{reference}</span>
      </div>

      <p className="text-xs text-slate-500 mt-4">{t('bankTransfer.pendingNote')}</p>
    </div>
  );
}
