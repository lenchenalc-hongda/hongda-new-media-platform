'use client';

import React from 'react';
import ProductionSpareRateNotice from './ProductionSpareRateNotice';
import {
  PRODUCTION_FILM_UNIT_OPTIONS,
  type ProductionOrderDraft,
  type ProductionOrderEntryFieldKey,
  type ProductionOrderFieldErrors,
} from '@/lib/workshop-orders/office-entry';
import type { SpareRateResult } from '@/lib/workshop-orders/production-quantity';

const inputClassName =
  'mt-1 min-h-11 w-full rounded-lg border border-gray-300 bg-white px-3 py-2 text-sm text-gray-900 outline-none focus:border-blue-500 focus:ring-1 focus:ring-blue-500 disabled:bg-gray-100';

function RadioChoice({
  name,
  value,
  checked,
  label,
  disabled,
  onChange,
}: {
  readonly name: string;
  readonly value: string;
  readonly checked: boolean;
  readonly label: string;
  readonly disabled: boolean;
  readonly onChange: (value: string) => void;
}) {
  return (
    <label className="flex min-h-10 cursor-pointer items-center gap-2 rounded-md border border-gray-200 bg-white px-3 text-xs font-medium text-gray-800">
      <input
        type="radio"
        name={name}
        value={value}
        checked={checked}
        disabled={disabled}
        onChange={() => onChange(value)}
        className="h-4 w-4 border-gray-300 text-blue-600 focus:ring-blue-500"
      />
      {label}
    </label>
  );
}

export default function ProductionMaterialRequirements({
  draft,
  errors,
  disabled = false,
  spareRate,
  onChange,
}: {
  readonly draft: ProductionOrderDraft;
  readonly errors: ProductionOrderFieldErrors;
  readonly disabled?: boolean;
  readonly spareRate: SpareRateResult | null;
  readonly onChange: (
    key: ProductionOrderEntryFieldKey,
    value: string | boolean,
  ) => void;
}) {
  return (
    <div className="space-y-5">
      <section className="rounded-lg border border-slate-200 bg-slate-50 p-3">
        <h3 className="text-sm font-semibold text-slate-950">客户来料</h3>
        <div className="mt-3 grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
          <label htmlFor="incomingMaterialQuantity" className="text-xs font-medium text-gray-700">
            来料数量（件）<span className="ml-1 text-red-600">*</span>
            <input
              id="incomingMaterialQuantity"
              type="number"
              inputMode="numeric"
              min={0}
              step={1}
              disabled={disabled}
              value={draft.incomingMaterialQuantity}
              onChange={event =>
                onChange('incomingMaterialQuantity', event.target.value)}
              className={inputClassName}
            />
            <span className="mt-1 block text-xs font-normal text-gray-500">
              不是当前批次数量，也不代表车间实际收货。
            </span>
            {errors.incomingMaterialQuantity && (
              <span className="mt-1 block text-xs font-normal text-red-600">
                {errors.incomingMaterialQuantity}
              </span>
            )}
          </label>
          <label htmlFor="incomingMaterialArrivalDate" className="text-xs font-medium text-gray-700">
            到位日期<span className="ml-1 text-red-600">*</span>
            <input
              id="incomingMaterialArrivalDate"
              type="date"
              disabled={disabled}
              value={draft.incomingMaterialArrivalDate}
              onChange={event =>
                onChange('incomingMaterialArrivalDate', event.target.value)}
              className={inputClassName}
            />
            {errors.incomingMaterialArrivalDate && (
              <span className="mt-1 block text-xs font-normal text-red-600">
                {errors.incomingMaterialArrivalDate}
              </span>
            )}
          </label>
          <fieldset>
            <legend className="text-xs font-medium text-gray-700">
              到位状态<span className="ml-1 text-red-600">*</span>
            </legend>
            <div className="mt-1 flex flex-wrap gap-2">
              <RadioChoice name="incomingMaterialArrivalStatus" value="EXPECTED"
                checked={draft.incomingMaterialArrivalStatus === 'EXPECTED'}
                label="预计到位" disabled={disabled}
                onChange={value => onChange('incomingMaterialArrivalStatus', value)} />
              <RadioChoice name="incomingMaterialArrivalStatus" value="ARRIVED"
                checked={draft.incomingMaterialArrivalStatus === 'ARRIVED'}
                label="已到位" disabled={disabled}
                onChange={value => onChange('incomingMaterialArrivalStatus', value)} />
            </div>
            {errors.incomingMaterialArrivalStatus && (
              <span className="mt-1 block text-xs text-red-600">
                {errors.incomingMaterialArrivalStatus}
              </span>
            )}
          </fieldset>
        </div>
      </section>

      <section className="rounded-lg border border-slate-200 bg-slate-50 p-3">
        <h3 className="text-sm font-semibold text-slate-950">花膜</h3>
        <div className="mt-3 grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
          <label htmlFor="filmQuantity" className="text-xs font-medium text-gray-700">
            花膜数量<span className="ml-1 text-red-600">*</span>
            <input
              id="filmQuantity"
              type="number"
              min="0.001"
              step="0.001"
              disabled={disabled}
              value={draft.filmQuantity}
              onChange={event => onChange('filmQuantity', event.target.value)}
              className={inputClassName}
            />
            {errors.filmQuantity && (
              <span className="mt-1 block text-xs font-normal text-red-600">
                {errors.filmQuantity}
              </span>
            )}
          </label>
          <label htmlFor="filmQuantityUnit" className="text-xs font-medium text-gray-700">
            数量单位<span className="ml-1 text-red-600">*</span>
            <select
              id="filmQuantityUnit"
              disabled={disabled}
              value={draft.filmQuantityUnit}
              onChange={event => onChange('filmQuantityUnit', event.target.value)}
              className={inputClassName}
            >
              <option value="">请选择单位</option>
              {PRODUCTION_FILM_UNIT_OPTIONS.map(option => (
                <option key={option.value} value={option.value}>{option.label}</option>
              ))}
            </select>
            {errors.filmQuantityUnit && (
              <span className="mt-1 block text-xs font-normal text-red-600">
                {errors.filmQuantityUnit}
              </span>
            )}
          </label>
          <label htmlFor="filmArrivalDate" className="text-xs font-medium text-gray-700">
            到位日期<span className="ml-1 text-red-600">*</span>
            <input
              id="filmArrivalDate"
              type="date"
              disabled={disabled}
              value={draft.filmArrivalDate}
              onChange={event => onChange('filmArrivalDate', event.target.value)}
              className={inputClassName}
            />
            {errors.filmArrivalDate && (
              <span className="mt-1 block text-xs font-normal text-red-600">
                {errors.filmArrivalDate}
              </span>
            )}
          </label>
          <fieldset>
            <legend className="text-xs font-medium text-gray-700">
              到位状态<span className="ml-1 text-red-600">*</span>
            </legend>
            <div className="mt-1 flex flex-wrap gap-2">
              <RadioChoice name="filmArrivalStatus" value="EXPECTED"
                checked={draft.filmArrivalStatus === 'EXPECTED'}
                label="预计到位" disabled={disabled}
                onChange={value => onChange('filmArrivalStatus', value)} />
              <RadioChoice name="filmArrivalStatus" value="ARRIVED"
                checked={draft.filmArrivalStatus === 'ARRIVED'}
                label="已到位" disabled={disabled}
                onChange={value => onChange('filmArrivalStatus', value)} />
            </div>
            {errors.filmArrivalStatus && (
              <span className="mt-1 block text-xs text-red-600">
                {errors.filmArrivalStatus}
              </span>
            )}
          </fieldset>
        </div>
      </section>

      <div className="grid gap-3 lg:grid-cols-2">
        <fieldset className="rounded-lg border border-slate-200 bg-slate-50 p-3">
          <legend className="px-1 text-sm font-semibold text-slate-950">
            夹具
          </legend>
          <p className="mt-1 text-xs text-gray-600">
            请明确选择当前状态。办公室报告不代表车间已完成适配核验。
          </p>
          <div className="mt-3 flex flex-wrap gap-2">
            <RadioChoice name="fixtureArrivalStatus" value="ARRIVED"
              checked={draft.fixtureArrivalStatus === 'ARRIVED'}
              label="已到位" disabled={disabled}
              onChange={value => {
                onChange('fixtureArrivalStatus', value);
                onChange('fixtureExpectedDate', '');
              }} />
            <RadioChoice name="fixtureArrivalStatus" value="EXPECTED"
              checked={draft.fixtureArrivalStatus === 'EXPECTED'}
              label="预计到位" disabled={disabled}
              onChange={value => onChange('fixtureArrivalStatus', value)} />
          </div>
          {draft.fixtureArrivalStatus === 'ARRIVED' && (
            <p className="mt-2 rounded-md bg-white p-2 text-xs font-medium text-emerald-800">
              夹具已到位
            </p>
          )}
          {draft.fixtureArrivalStatus === 'EXPECTED' && (
            <label htmlFor="fixtureExpectedDate" className="mt-3 block text-xs font-medium text-gray-700">
              夹具预计到位日期<span className="ml-1 text-red-600">*</span>
              <input
                id="fixtureExpectedDate"
                type="date"
                disabled={disabled}
                value={draft.fixtureExpectedDate}
                onChange={event =>
                  onChange('fixtureExpectedDate', event.target.value)}
                className={inputClassName}
              />
              {errors.fixtureExpectedDate && (
                <span className="mt-1 block text-xs font-normal text-red-600">
                  {errors.fixtureExpectedDate}
                </span>
              )}
            </label>
          )}
          {errors.fixtureArrivalStatus && (
            <p className="mt-2 text-xs text-red-600">{errors.fixtureArrivalStatus}</p>
          )}
        </fieldset>

        <fieldset className="rounded-lg border border-slate-200 bg-slate-50 p-3">
          <legend className="px-1 text-sm font-semibold text-slate-950">
            胶轮
          </legend>
          <div className="flex flex-wrap items-start justify-between gap-2">
            <p className="mt-1 text-xs text-gray-600">默认不需要，仅特殊产品按需开启。</p>
            <label className="flex min-h-10 items-center gap-2 rounded-md border border-gray-200 bg-white px-3 text-xs font-medium text-gray-800">
              <input
                id="rollerRequired"
                type="checkbox"
                checked={draft.rollerRequired}
                disabled={disabled}
                onChange={event => {
                  onChange('rollerRequired', event.target.checked);
                  if (!event.target.checked) {
                    onChange('rollerArrivalStatus', '');
                    onChange('rollerExpectedDate', '');
                  }
                }}
                className="h-4 w-4 rounded border-gray-300 text-blue-600 focus:ring-blue-500"
              />
              需要胶轮
            </label>
          </div>
          {draft.rollerRequired && (
            <div className="mt-3">
              <div className="flex flex-wrap gap-2">
                <RadioChoice name="rollerArrivalStatus" value="ARRIVED"
                  checked={draft.rollerArrivalStatus === 'ARRIVED'}
                  label="已到位" disabled={disabled}
                  onChange={value => {
                    onChange('rollerArrivalStatus', value);
                    onChange('rollerExpectedDate', '');
                  }} />
                <RadioChoice name="rollerArrivalStatus" value="EXPECTED"
                  checked={draft.rollerArrivalStatus === 'EXPECTED'}
                  label="预计到位" disabled={disabled}
                  onChange={value => onChange('rollerArrivalStatus', value)} />
              </div>
              {draft.rollerArrivalStatus === 'EXPECTED' && (
                <label htmlFor="rollerExpectedDate" className="mt-3 block text-xs font-medium text-gray-700">
                  胶轮预计到位日期<span className="ml-1 text-red-600">*</span>
                  <input
                    id="rollerExpectedDate"
                    type="date"
                    disabled={disabled}
                    value={draft.rollerExpectedDate}
                    onChange={event =>
                      onChange('rollerExpectedDate', event.target.value)}
                    className={inputClassName}
                  />
                  {errors.rollerExpectedDate && (
                    <span className="mt-1 block text-xs font-normal text-red-600">
                      {errors.rollerExpectedDate}
                    </span>
                  )}
                </label>
              )}
              {errors.rollerArrivalStatus && (
                <p className="mt-2 text-xs text-red-600">{errors.rollerArrivalStatus}</p>
              )}
            </div>
          )}
        </fieldset>
      </div>

      <ProductionSpareRateNotice result={spareRate} />
    </div>
  );
}
